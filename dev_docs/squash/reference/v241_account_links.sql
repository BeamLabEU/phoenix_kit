-- Generated V241 reference: links between accounts, and mutual relationship types.
ALTER TABLE ONLY __SCHEMA__.phoenix_kit_account_links
    ADD CONSTRAINT phoenix_kit_account_links_pkey PRIMARY KEY (uuid);

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_account_links
    ADD CONSTRAINT pk_account_links_created_by_fkey FOREIGN KEY (created_by_uuid) REFERENCES __SCHEMA__.phoenix_kit_users(uuid) ON DELETE SET NULL;

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_account_links
    ADD CONSTRAINT pk_account_links_ended_by_fkey FOREIGN KEY (ended_by_uuid) REFERENCES __SCHEMA__.phoenix_kit_users(uuid) ON DELETE SET NULL;

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_account_links
    ADD CONSTRAINT pk_account_links_from_fkey FOREIGN KEY (from_uuid) REFERENCES __SCHEMA__.phoenix_kit_users(uuid) ON DELETE CASCADE;

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_account_links
    ADD CONSTRAINT pk_account_links_relationship_type_fkey FOREIGN KEY (relationship_type_uuid) REFERENCES __SCHEMA__.phoenix_kit_relationship_types(uuid) ON DELETE RESTRICT;

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_account_links
    ADD CONSTRAINT pk_account_links_to_fkey FOREIGN KEY (to_uuid) REFERENCES __SCHEMA__.phoenix_kit_users(uuid) ON DELETE CASCADE;

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_relationship_types
    ADD CONSTRAINT phoenix_kit_relationship_types_pkey PRIMARY KEY (uuid);

CREATE INDEX phoenix_kit_account_links_from_index ON __SCHEMA__.phoenix_kit_account_links USING btree (from_uuid);

CREATE INDEX phoenix_kit_account_links_to_index ON __SCHEMA__.phoenix_kit_account_links USING btree (to_uuid);

CREATE INDEX phoenix_kit_account_links_type_index ON __SCHEMA__.phoenix_kit_account_links USING btree (relationship_type_uuid);

CREATE TABLE __SCHEMA__.phoenix_kit_account_links (
    uuid uuid DEFAULT __SCHEMA__.uuid_generate_v7() NOT NULL,
    from_uuid uuid NOT NULL,
    to_uuid uuid NOT NULL,
    relationship_type_uuid uuid NOT NULL,
    created_by_uuid uuid,
    ended_at timestamp(0) without time zone,
    ended_by_uuid uuid,
    metadata jsonb DEFAULT '{}'::jsonb NOT NULL,
    inserted_at timestamp(0) without time zone DEFAULT now() NOT NULL,
    updated_at timestamp(0) without time zone DEFAULT now() NOT NULL,
    CONSTRAINT phoenix_kit_account_links_not_self_check CHECK ((from_uuid <> to_uuid))
);

CREATE TABLE __SCHEMA__.phoenix_kit_relationship_types (
    uuid uuid DEFAULT __SCHEMA__.uuid_generate_v7() NOT NULL,
    key character varying(64) NOT NULL,
    data jsonb DEFAULT '{}'::jsonb NOT NULL,
    from_kind character varying(20) NOT NULL,
    to_kind character varying(20) NOT NULL,
    can_act boolean DEFAULT false NOT NULL,
    can_manage boolean DEFAULT false NOT NULL,
    status character varying(20) DEFAULT 'active'::character varying NOT NULL,
    "position" integer DEFAULT 0 NOT NULL,
    builtin boolean DEFAULT false NOT NULL,
    inserted_at timestamp(0) without time zone DEFAULT now() NOT NULL,
    updated_at timestamp(0) without time zone DEFAULT now() NOT NULL,
    mutual boolean DEFAULT false NOT NULL,
    CONSTRAINT phoenix_kit_relationship_types_act_check CHECK (((NOT can_act) OR (((from_kind)::text = 'person'::text) AND ((to_kind)::text = 'organization'::text)))),
    CONSTRAINT phoenix_kit_relationship_types_kinds_check CHECK ((((from_kind)::text = ANY ((ARRAY['person'::character varying, 'organization'::character varying])::text[])) AND ((to_kind)::text = ANY ((ARRAY['person'::character varying, 'organization'::character varying])::text[])))),
    CONSTRAINT phoenix_kit_relationship_types_manage_check CHECK (((NOT can_manage) OR can_act)),
    CONSTRAINT phoenix_kit_relationship_types_mutual_check CHECK (((NOT mutual) OR ((NOT can_act) AND ((from_kind)::text = (to_kind)::text)))),
    CONSTRAINT phoenix_kit_relationship_types_status_check CHECK (((status)::text = ANY ((ARRAY['active'::character varying, 'archived'::character varying])::text[])))
);

CREATE UNIQUE INDEX phoenix_kit_account_links_live_index ON __SCHEMA__.phoenix_kit_account_links USING btree (from_uuid, to_uuid, relationship_type_uuid) WHERE (ended_at IS NULL);

CREATE UNIQUE INDEX phoenix_kit_relationship_types_key_index ON __SCHEMA__.phoenix_kit_relationship_types USING btree (key);