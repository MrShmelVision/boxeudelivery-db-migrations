-- The existing M-OEM project adopts manufacturer part numbers for supplier declarations.
WITH configured_project AS (
    UPDATE crm.project
    SET product_identification = 'MANUFACTURER_PART_NUMBER',
        version = version + 1,
        updated_by_subject = 'migration:v186',
        updated_at = CURRENT_TIMESTAMP
    WHERE id = '1bcdffe2-2f67-4048-b7c7-7411c36a846a'
      AND product_identification = 'GTIN'
    RETURNING id
)
INSERT INTO crm.project_audit_event (id, project_id, event_type, actor_subject, details)
SELECT md5('v186-m-oem-part-numbers:' || id::TEXT)::UUID,
       id,
       'UPDATED',
       'migration:v186',
       jsonb_build_object(
           'previousProductIdentification', 'GTIN',
           'productIdentification', 'MANUFACTURER_PART_NUMBER'
       )
FROM configured_project;
