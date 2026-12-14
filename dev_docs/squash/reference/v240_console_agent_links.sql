-- Generated V240 reference: the PhoenixKit Console links.
ALTER TABLE ONLY __SCHEMA__.phoenix_kit_console_agent_links
    ADD CONSTRAINT phoenix_kit_console_agent_links_linking_user_uuid_fkey FOREIGN KEY (linking_user_uuid) REFERENCES __SCHEMA__.phoenix_kit_users(uuid) ON DELETE SET NULL;

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_console_agent_links
    ADD CONSTRAINT phoenix_kit_console_agent_links_pkey PRIMARY KEY (uuid);

CREATE INDEX phoenix_kit_console_agent_links_status_index ON __SCHEMA__.phoenix_kit_console_agent_links USING btree (status);

CREATE TABLE __SCHEMA__.phoenix_kit_console_agent_links (
    uuid uuid DEFAULT __SCHEMA__.uuid_generate_v7() NOT NULL,
    console_url text NOT NULL,
    status character varying(32) DEFAULT 'enrolling'::character varying NOT NULL,
    console_name text,
    org_name text,
    console_site_id character varying(64),
    console_link_id character varying(64),
    console_public_key text,
    console_key_id character varying(32),
    public_key text NOT NULL,
    key_id character varying(32) NOT NULL,
    private_key text NOT NULL,
    state_hash character varying(64),
    state_expires_at timestamp(0) without time zone,
    linking_user_uuid uuid,
    bound_url text NOT NULL,
    chain_current text,
    chain_next text,
    next_due_at timestamp(0) without time zone,
    lease_until timestamp(0) without time zone,
    failures integer DEFAULT 0 NOT NULL,
    last_check_in_at timestamp(0) without time zone,
    last_success_at timestamp(0) without time zone,
    last_reply_status character varying(32),
    last_error text,
    settings jsonb DEFAULT '{}'::jsonb NOT NULL,
    live_lease_until timestamp(0) without time zone,
    live_owner character varying(160),
    live_fence bigint DEFAULT 0 NOT NULL,
    inserted_at timestamp(0) without time zone DEFAULT now() NOT NULL,
    updated_at timestamp(0) without time zone DEFAULT now() NOT NULL
);

CREATE UNIQUE INDEX phoenix_kit_console_agent_links_console_link_id_index ON __SCHEMA__.phoenix_kit_console_agent_links USING btree (console_link_id) WHERE (console_link_id IS NOT NULL);

CREATE UNIQUE INDEX phoenix_kit_console_agent_links_state_hash_index ON __SCHEMA__.phoenix_kit_console_agent_links USING btree (state_hash) WHERE (state_hash IS NOT NULL);