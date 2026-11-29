ALTER TABLE crm.project_supplier_member
    DROP CONSTRAINT fk_project_supplier_member_project_member,
    ADD CONSTRAINT fk_project_supplier_member_account
        FOREIGN KEY (account_id) REFERENCES crm.account(id) ON DELETE RESTRICT;
