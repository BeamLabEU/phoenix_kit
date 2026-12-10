-- Generated V239 reference: the session tokens with their last-used column.
ALTER TABLE ONLY __SCHEMA__.phoenix_kit_users_tokens
    ADD CONSTRAINT fk_users_tokens_user_uuid FOREIGN KEY (user_uuid) REFERENCES __SCHEMA__.phoenix_kit_users(uuid) ON DELETE CASCADE;

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_users_tokens
    ADD CONSTRAINT phoenix_kit_users_tokens_pkey PRIMARY KEY (uuid);

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_users_tokens
    ADD CONSTRAINT pk_tokens_acting_session_fkey FOREIGN KEY (acting_session_uuid) REFERENCES __SCHEMA__.phoenix_kit_users_tokens(uuid) ON DELETE CASCADE;

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_users_tokens
    ADD CONSTRAINT pk_tokens_organization_manager_fkey FOREIGN KEY (organization_manager_uuid) REFERENCES __SCHEMA__.phoenix_kit_organization_managers(uuid) ON DELETE CASCADE;

CREATE INDEX phoenix_kit_users_tokens_acting_session_uuid_index ON __SCHEMA__.phoenix_kit_users_tokens USING btree (acting_session_uuid);

CREATE INDEX phoenix_kit_users_tokens_ip_address_index ON __SCHEMA__.phoenix_kit_users_tokens USING btree (ip_address);

CREATE INDEX phoenix_kit_users_tokens_organization_manager_index ON __SCHEMA__.phoenix_kit_users_tokens USING btree (organization_manager_uuid);

CREATE INDEX phoenix_kit_users_tokens_token_ip_address_user_agent_hash_index ON __SCHEMA__.phoenix_kit_users_tokens USING btree (token, ip_address, user_agent_hash);

CREATE INDEX phoenix_kit_users_tokens_user_agent_hash_index ON __SCHEMA__.phoenix_kit_users_tokens USING btree (user_agent_hash);

CREATE INDEX phoenix_kit_users_tokens_user_uuid_idx ON __SCHEMA__.phoenix_kit_users_tokens USING btree (user_uuid);

CREATE TABLE __SCHEMA__.phoenix_kit_users_tokens (
    token bytea NOT NULL,
    context character varying(255) NOT NULL,
    sent_to character varying(255),
    inserted_at timestamp with time zone NOT NULL,
    ip_address character varying(255),
    user_agent_hash character varying(255),
    uuid uuid DEFAULT __SCHEMA__.uuid_generate_v7() NOT NULL,
    user_uuid uuid,
    browser character varying(100),
    os character varying(100),
    active_role_uuid uuid,
    acting_session_uuid uuid,
    organization_manager_uuid uuid,
    last_used_at timestamp with time zone,
    CONSTRAINT phoenix_kit_users_tokens_acting_pair_check CHECK ((((acting_session_uuid IS NULL) AND (organization_manager_uuid IS NULL)) OR ((acting_session_uuid IS NOT NULL) AND (organization_manager_uuid IS NOT NULL) AND ((context)::text = 'session'::text)))),
    CONSTRAINT user_uuid_required_for_non_registration_tokens CHECK (
CASE
    WHEN ((context)::text = 'magic_link_registration'::text) THEN true
    ELSE (user_uuid IS NOT NULL)
END)
);

CREATE UNIQUE INDEX phoenix_kit_users_tokens_context_token_index ON __SCHEMA__.phoenix_kit_users_tokens USING btree (context, token);

CREATE UNIQUE INDEX phoenix_kit_users_tokens_uuid_idx ON __SCHEMA__.phoenix_kit_users_tokens USING btree (uuid);