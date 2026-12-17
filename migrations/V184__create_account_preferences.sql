CREATE TABLE crm.account_preferences (
    account_id UUID PRIMARY KEY REFERENCES crm.account(id) ON DELETE CASCADE,
    task_dashboard_project_id UUID REFERENCES crm.project(id) ON DELETE SET NULL
);

CREATE INDEX ix_account_preferences_task_dashboard_project
    ON crm.account_preferences (task_dashboard_project_id)
    WHERE task_dashboard_project_id IS NOT NULL;
