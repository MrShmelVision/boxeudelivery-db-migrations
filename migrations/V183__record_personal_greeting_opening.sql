CREATE TABLE crm.personal_greeting_opening (
    account_id UUID NOT NULL REFERENCES crm.account(id),
    greeting_code VARCHAR(80) NOT NULL,
    opened_at TIMESTAMPTZ NOT NULL,
    PRIMARY KEY (account_id, greeting_code)
);
