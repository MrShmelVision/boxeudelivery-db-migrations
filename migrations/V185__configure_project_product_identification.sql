ALTER TABLE crm.project
    ADD COLUMN product_identification VARCHAR(24) NOT NULL DEFAULT 'GTIN',
    ADD CONSTRAINT ck_project_product_identification
        CHECK (product_identification IN ('GTIN', 'MANUFACTURER_PART_NUMBER'));
