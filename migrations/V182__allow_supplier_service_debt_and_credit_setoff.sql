ALTER TABLE crm.settlement_supplier_statement ADD COLUMN calculation_version INTEGER NOT NULL DEFAULT 1 CHECK (calculation_version IN (1,2));

ALTER TABLE crm.settlement_supplier_statement
    DROP CONSTRAINT ck_settlement_supplier_statement_amounts;
ALTER TABLE crm.settlement_supplier_statement
    ADD CONSTRAINT ck_settlement_supplier_statement_amounts CHECK (
        gross_amount >= 0
        AND deduction_amount >= 0
        AND (gross_amount > 0 OR deduction_amount > 0)
        AND net_amount = gross_amount - deduction_amount
    );

CREATE TABLE crm.settlement_supplier_service_debt_allocation (
    id UUID PRIMARY KEY,
    statement_id UUID NOT NULL REFERENCES crm.settlement_supplier_statement(id) ON DELETE RESTRICT,
    entitlement_id UUID NOT NULL REFERENCES crm.settlement_supplier_entitlement(id) ON DELETE RESTRICT,
    amount NUMERIC(19,4) NOT NULL CHECK (amount > 0),
    created_at TIMESTAMPTZ NOT NULL
);
CREATE INDEX ix_supplier_service_debt_statement
    ON crm.settlement_supplier_service_debt_allocation(statement_id);
CREATE INDEX ix_supplier_service_debt_entitlement
    ON crm.settlement_supplier_service_debt_allocation(entitlement_id);
CREATE INDEX ix_supplier_service_debt_open_scope
    ON crm.settlement_supplier_statement(project_id, supplier_id, currency_code, created_at, id)
    WHERE net_amount < 0;

CREATE VIEW crm.supplier_entitlement_deduction AS
    SELECT entitlement_id, SUM(amount) AS deduction_amount
    FROM (
        SELECT entitlement_id, deduction_amount AS amount
        FROM crm.settlement_supplier_statement_entitlement
        UNION ALL
        SELECT entitlement_id, amount
        FROM crm.settlement_supplier_service_debt_allocation
    ) deductions
    GROUP BY entitlement_id;

CREATE FUNCTION crm.enforce_supplier_service_debt_allocation() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    statement crm.settlement_supplier_statement%ROWTYPE;
    entitlement crm.settlement_supplier_entitlement%ROWTYPE;
    debt NUMERIC;
    available NUMERIC;
BEGIN
    IF TG_OP <> 'INSERT' THEN
        RAISE EXCEPTION 'Supplier service debt allocations are immutable' USING ERRCODE = '23514';
    END IF;
    SELECT * INTO STRICT statement FROM crm.settlement_supplier_statement WHERE id = NEW.statement_id;
    PERFORM pg_advisory_xact_lock(hashtextextended('supplier-finance:' || statement.project_id || ':' || statement.supplier_id, 0));
    SELECT * INTO STRICT statement FROM crm.settlement_supplier_statement WHERE id = NEW.statement_id FOR UPDATE;
    SELECT * INTO STRICT entitlement FROM crm.settlement_supplier_entitlement WHERE id = NEW.entitlement_id FOR UPDATE;
    IF statement.project_id <> entitlement.project_id OR statement.supplier_id <> entitlement.supplier_id
       OR statement.currency_code <> entitlement.currency_code OR statement.net_amount >= 0 THEN
        RAISE EXCEPTION 'Supplier service debt allocation scope is invalid' USING ERRCODE = '23514';
    END IF;
    SELECT -statement.net_amount - COALESCE(SUM(amount),0) INTO debt
    FROM crm.settlement_supplier_service_debt_allocation WHERE statement_id = statement.id;
    SELECT entitlement.amount
        - COALESCE((SELECT SUM(amount) FROM crm.settlement_supplier_payout_allocation WHERE entitlement_id = entitlement.id),0)
        - COALESCE((SELECT deduction_amount FROM crm.supplier_entitlement_deduction WHERE entitlement_id = entitlement.id),0)
    INTO available;
    IF NEW.amount > debt OR NEW.amount > available THEN
        RAISE EXCEPTION 'Supplier service debt allocation exceeds available amount' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END
$$;
CREATE TRIGGER supplier_service_debt_allocation_guard
    BEFORE INSERT OR UPDATE OR DELETE ON crm.settlement_supplier_service_debt_allocation
    FOR EACH ROW EXECUTE FUNCTION crm.enforce_supplier_service_debt_allocation();

CREATE FUNCTION crm.enforce_supplier_payout_available_credit() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    entitlement crm.settlement_supplier_entitlement%ROWTYPE;
    available NUMERIC;
BEGIN
    SELECT * INTO STRICT entitlement FROM crm.settlement_supplier_entitlement WHERE id = NEW.entitlement_id;
    PERFORM pg_advisory_xact_lock(hashtextextended('supplier-finance:' || entitlement.project_id || ':' || entitlement.supplier_id, 0));
    SELECT * INTO STRICT entitlement FROM crm.settlement_supplier_entitlement WHERE id = NEW.entitlement_id FOR UPDATE;
    SELECT entitlement.amount
        - COALESCE((SELECT SUM(amount) FROM crm.settlement_supplier_payout_allocation WHERE entitlement_id = entitlement.id),0)
        - COALESCE((SELECT deduction_amount FROM crm.supplier_entitlement_deduction WHERE entitlement_id = entitlement.id),0)
    INTO available;
    IF NEW.amount > available THEN
        RAISE EXCEPTION 'Supplier payout exceeds available credit' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END
$$;
CREATE TRIGGER supplier_payout_available_credit_guard
    BEFORE INSERT ON crm.settlement_supplier_payout_allocation
    FOR EACH ROW EXECUTE FUNCTION crm.enforce_supplier_payout_available_credit();

CREATE OR REPLACE FUNCTION crm.customer_order_lifecycle(order_id uuid) RETURNS text
LANGUAGE sql STABLE PARALLEL SAFE
AS $$
    SELECT CASE
        WHEN customer_order.status_code = 'CANCELLED' THEN 'COMPLETED'
        WHEN customer_order.status_code <> 'FULFILLED' THEN 'ACTIVE'
        WHEN EXISTS (
            SELECT 1
            FROM crm.customer_order_line line
            WHERE line.customer_order_id = customer_order.id
              AND line.status_code <> 'REMOVED'
              AND (customer_order.order_kind_code <> 'MINI' OR line.unit_price > 0)
              AND NOT EXISTS (SELECT 1 FROM crm.cargo_sales_unit unit WHERE unit.customer_order_line_id=line.id AND unit.supplier_amount=0)
              AND NOT EXISTS (
                  SELECT 1
                  FROM crm.settlement_supplier_entitlement entitlement
                  WHERE entitlement.customer_order_line_id = line.id
              )
        ) OR EXISTS (
            SELECT 1
            FROM crm.settlement_supplier_entitlement entitlement
            LEFT JOIN crm.supplier_entitlement_deduction statement_entitlement
              ON statement_entitlement.entitlement_id = entitlement.id
            WHERE entitlement.customer_order_id = customer_order.id
              AND entitlement.amount > COALESCE(statement_entitlement.deduction_amount, 0) + COALESCE((
                  SELECT SUM(allocation.amount)
                  FROM crm.settlement_supplier_payout_allocation allocation
                  LEFT JOIN crm.settlement_supplier_payout_leg leg
                    ON leg.payout_operation_id = allocation.payout_operation_id
                  LEFT JOIN crm.settlement_supplier_payout_document_acknowledgement document_acknowledgement
                    ON document_acknowledgement.payout_document_id = leg.payout_document_id
                  LEFT JOIN crm.settlement_supplier_payout_acknowledgement legacy_acknowledgement
                    ON legacy_acknowledgement.payout_operation_id = allocation.payout_operation_id
                  WHERE allocation.entitlement_id = entitlement.id
                    AND (
                        document_acknowledgement.decision_code = 'RECEIVED'
                        OR (
                            document_acknowledgement.payout_document_id IS NULL
                            AND legacy_acknowledgement.decision_code = 'RECEIVED'
                            AND NOT EXISTS (
                                SELECT 1
                                FROM crm.settlement_supplier_payout_leg other_leg
                                WHERE other_leg.payout_document_id = leg.payout_document_id
                                  AND other_leg.id <> leg.id
                            )
                        )
                    )
              ), 0)
        ) OR EXISTS (
            SELECT 1 FROM crm.settlement_supplier_statement_deduction deduction
            JOIN crm.settlement_supplier_statement statement ON statement.id=deduction.statement_id
            WHERE deduction.customer_order_id=customer_order.id AND statement.net_amount < 0
              AND -statement.net_amount > COALESCE((SELECT SUM(allocation.amount)
                  FROM crm.settlement_supplier_service_debt_allocation allocation
                  WHERE allocation.statement_id=statement.id),0)
        ) THEN 'SETTLEMENT_PENDING'
        ELSE 'COMPLETED'
    END
    FROM crm.customer_order
    WHERE customer_order.id = order_id
$$;
