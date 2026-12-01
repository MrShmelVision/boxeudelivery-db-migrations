\set ON_ERROR_STOP on
DO $$ BEGIN
    IF current_database() <> 'boxeudelivery_validation' THEN
        RAISE EXCEPTION 'Disposable verification database required';
    END IF;
END $$;
BEGIN;
CREATE FUNCTION pg_temp.verify(passed BOOLEAN, scenario TEXT) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
    IF passed IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'FAIL %', scenario;
    END IF;
    RAISE NOTICE 'PASS %', scenario;
END $$;
CREATE FUNCTION pg_temp.service_operation(p UUID,s UUID,c TEXT,a NUMERIC) RETURNS UUID LANGUAGE plpgsql AS $$
DECLARE operation_id UUID := gen_random_uuid();
BEGIN
    INSERT INTO crm.settlement_money_operation(id,client_operation_id,operation_type,project_id,supplier_id,
        counterparty_type,amount,currency_code,counterparty_delta,reason,occurred_at,confirmed_at,
        created_by_subject,confirmed_by_subject)
    VALUES(operation_id,gen_random_uuid(),'COUNTERPARTY_ADJUSTMENT',p,s,'SUPPLIER',a,c,a,
        'Disposable trigger fixture',now(),now(),'verification','verification');
    RETURN operation_id;
END $$;
CREATE FUNCTION pg_temp.service_credit(p UUID,s UUID,c TEXT,a NUMERIC) RETURNS UUID LANGUAGE plpgsql AS $$
DECLARE collection_id UUID := gen_random_uuid(); entitlement_id UUID := gen_random_uuid();
BEGIN
    INSERT INTO crm.settlement_supplier_money_collection(id,project_id,supplier_id,currency_code,
        expected_amount,status_code,created_by_subject,created_at,purpose,client_request_id,request_fingerprint)
    VALUES(collection_id,p,s,c,a,'OPEN','verification',now(),'Disposable trigger fixture',gen_random_uuid(),repeat('a',64));
    INSERT INTO crm.settlement_supplier_entitlement(id,accrual_operation_id,project_id,supplier_id,
        supplier_money_collection_id,item_name_snapshot,amount,original_amount,currency_code,occurred_at)
    VALUES(entitlement_id,pg_temp.service_operation(p,s,c,a),p,s,collection_id,'Disposable credit',a,a,c,now());
    RETURN entitlement_id;
END $$;
DO $$
DECLARE
    p UUID := '11111111-1111-4111-8111-111111111111';
    s UUID := '22222222-2222-4222-8222-222222222222';
    other_supplier UUID := gen_random_uuid();
    other_project UUID := gen_random_uuid();
    debt_id UUID := gen_random_uuid();
    positive_id UUID := gen_random_uuid();
    credit_id UUID;
    spare_id UUID;
    foreign_id UUID;
    probe_id UUID;
    allocation_id UUID := gen_random_uuid();
    payout_id UUID;
BEGIN
    INSERT INTO crm.supplier(id,display_name,status_code,created_by_subject,updated_by_subject)
    VALUES(other_supplier,'Service debt other supplier','ACTIVE','verification','verification');
    INSERT INTO crm.project(id,name,task_prefix,created_by_subject,updated_by_subject)
    VALUES(other_project,'Service debt other project','SVCDEBT','verification','verification');
    INSERT INTO crm.project_supplier(project_id,supplier_id,status_code,operating_mode,created_by_subject,updated_by_subject)
    VALUES(p,other_supplier,'ACTIVE','MINI','verification','verification'),
        (other_project,s,'ACTIVE','MINI','verification','verification');
    INSERT INTO crm.settlement_supplier_statement(id,client_operation_id,request_fingerprint,statement_number,
        project_id,supplier_id,currency_code,gross_amount,deduction_amount,net_amount,deduction_operation_id,
        occurred_at,created_by_subject,calculation_version)
    VALUES(debt_id,gen_random_uuid(),repeat('a',64),'SVC-DEBT-VERIFY',p,s,'PLN',0,50,-50,
        pg_temp.service_operation(p,s,'PLN',50),now(),'verification',2),
        (positive_id,gen_random_uuid(),repeat('b',64),'SVC-POS-VERIFY',p,s,'PLN',10,0,10,
        NULL,now(),'verification',2);
    RAISE NOTICE 'PASS service-only statement accepts zero gross and negative result';
    credit_id := pg_temp.service_credit(p,s,'PLN',100);
    spare_id := pg_temp.service_credit(p,s,'PLN',5);
    FOREACH probe_id IN ARRAY ARRAY[
        pg_temp.service_credit(p,other_supplier,'PLN',100),
        pg_temp.service_credit(other_project,s,'PLN',100),
        pg_temp.service_credit(p,s,'EUR',100)
    ] LOOP
        BEGIN
            INSERT INTO crm.settlement_supplier_service_debt_allocation VALUES(gen_random_uuid(),debt_id,probe_id,1,now());
            RAISE EXCEPTION 'Foreign service allocation accepted';
        EXCEPTION WHEN check_violation THEN
            RAISE NOTICE 'PASS service setoff rejects foreign supplier, project or currency';
        END;
    END LOOP;
    BEGIN
        INSERT INTO crm.settlement_supplier_service_debt_allocation VALUES(gen_random_uuid(),positive_id,credit_id,1,now());
        RAISE EXCEPTION 'Non-debt statement accepted';
    EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS service setoff requires negative statement'; END;
    BEGIN
        INSERT INTO crm.settlement_supplier_service_debt_allocation VALUES(gen_random_uuid(),debt_id,credit_id,51,now());
        RAISE EXCEPTION 'Excess debt setoff accepted';
    EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS service setoff cannot exceed remaining debt'; END;
    BEGIN
        INSERT INTO crm.settlement_supplier_service_debt_allocation VALUES(gen_random_uuid(),debt_id,spare_id,6,now());
        RAISE EXCEPTION 'Excess credit setoff accepted';
    EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS service setoff cannot exceed available credit'; END;
    INSERT INTO crm.settlement_supplier_service_debt_allocation VALUES(allocation_id,debt_id,credit_id,40,now());
    PERFORM pg_temp.verify((SELECT deduction_amount=40 FROM crm.supplier_entitlement_deduction WHERE entitlement_id=credit_id),
        'canonical deduction view includes noncash service setoff');
    BEGIN
        UPDATE crm.settlement_supplier_service_debt_allocation SET amount=30 WHERE id=allocation_id;
        RAISE EXCEPTION 'Service allocation update accepted';
    EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS service allocation update rejected'; END;
    BEGIN
        DELETE FROM crm.settlement_supplier_service_debt_allocation WHERE id=allocation_id;
        RAISE EXCEPTION 'Service allocation delete accepted';
    EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS service allocation delete rejected'; END;
    payout_id := pg_temp.service_operation(p,s,'PLN',60);
    BEGIN
        INSERT INTO crm.settlement_supplier_payout_allocation(payout_operation_id,entitlement_id,amount,currency_code)
        VALUES(payout_id,credit_id,61,'PLN');
        RAISE EXCEPTION 'Payout of credit consumed by service debt accepted';
    EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS payout cannot reuse a noncash setoff'; END;
    INSERT INTO crm.settlement_supplier_payout_allocation(payout_operation_id,entitlement_id,amount,currency_code)
    VALUES(payout_id,credit_id,60,'PLN');
    RAISE NOTICE 'PASS payout accepts exact remaining credit';
    BEGIN
        INSERT INTO crm.settlement_supplier_service_debt_allocation VALUES(gen_random_uuid(),debt_id,credit_id,1,now());
        RAISE EXCEPTION 'Service setoff reused paid credit';
    EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS service setoff cannot reuse actual payout'; END;
END $$;
ROLLBACK;
