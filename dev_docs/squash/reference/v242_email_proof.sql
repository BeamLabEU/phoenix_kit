-- Generated V242 reference: how an account's email address was proven.
ALTER TABLE ONLY __SCHEMA__.phoenix_kit_users
    ADD CONSTRAINT phoenix_kit_users_created_by_uuid_fkey FOREIGN KEY (created_by_uuid) REFERENCES __SCHEMA__.phoenix_kit_users(uuid) ON DELETE SET NULL;

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_users
    ADD CONSTRAINT phoenix_kit_users_organization_uuid_fkey FOREIGN KEY (organization_uuid) REFERENCES __SCHEMA__.phoenix_kit_users(uuid) ON DELETE SET NULL;

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_users
    ADD CONSTRAINT phoenix_kit_users_pkey PRIMARY KEY (uuid);

CREATE INDEX idx_users_active ON __SCHEMA__.phoenix_kit_users USING btree (is_active);

CREATE INDEX phoenix_kit_users_account_type_index ON __SCHEMA__.phoenix_kit_users USING btree (account_type);

CREATE INDEX phoenix_kit_users_created_by_uuid_index ON __SCHEMA__.phoenix_kit_users USING btree (created_by_uuid);

CREATE INDEX phoenix_kit_users_organization_uuid_index ON __SCHEMA__.phoenix_kit_users USING btree (organization_uuid);

CREATE INDEX phoenix_kit_users_reg_city_date_idx ON __SCHEMA__.phoenix_kit_users USING btree (registration_city, inserted_at);

CREATE INDEX phoenix_kit_users_reg_country_date_idx ON __SCHEMA__.phoenix_kit_users USING btree (registration_country, inserted_at);

CREATE INDEX phoenix_kit_users_reg_geo_idx ON __SCHEMA__.phoenix_kit_users USING btree (registration_country, registration_region, registration_city);

CREATE INDEX phoenix_kit_users_reg_ip_date_idx ON __SCHEMA__.phoenix_kit_users USING btree (registration_ip, inserted_at);

CREATE INDEX phoenix_kit_users_reg_region_date_idx ON __SCHEMA__.phoenix_kit_users USING btree (registration_region, inserted_at);

CREATE TABLE __SCHEMA__.phoenix_kit_users (
    email public.citext NOT NULL,
    hashed_password character varying(255) NOT NULL,
    first_name character varying(100),
    last_name character varying(100),
    is_active boolean DEFAULT true NOT NULL,
    confirmed_at timestamp with time zone,
    inserted_at timestamp with time zone NOT NULL,
    updated_at timestamp with time zone NOT NULL,
    username public.citext,
    registration_ip character varying(45),
    registration_country character varying(2),
    registration_region character varying(100),
    registration_city character varying(100),
    user_timezone character varying(64),
    custom_fields jsonb DEFAULT '{}'::jsonb,
    uuid uuid DEFAULT __SCHEMA__.uuid_generate_v7() NOT NULL,
    account_type character varying(20) DEFAULT 'person'::character varying NOT NULL,
    organization_name character varying(255),
    organization_uuid uuid,
    created_by_uuid uuid,
    google_email character varying(160),
    api_only boolean DEFAULT false NOT NULL,
    country character varying(2),
    managed_by_members boolean DEFAULT false NOT NULL,
    contact_email public.citext,
    email_proof jsonb,
    CONSTRAINT phoenix_kit_users_account_type_check CHECK (((account_type)::text = ANY ((ARRAY['person'::character varying, 'organization'::character varying])::text[]))),
    CONSTRAINT phoenix_kit_users_managed_organization_check CHECK (((NOT managed_by_members) OR (((account_type)::text = 'organization'::text) AND (NOT api_only))))
);

CREATE UNIQUE INDEX phoenix_kit_users_email_index ON __SCHEMA__.phoenix_kit_users USING btree (email);

CREATE UNIQUE INDEX phoenix_kit_users_username_uidx ON __SCHEMA__.phoenix_kit_users USING btree (username) WHERE (username IS NOT NULL);

CREATE UNIQUE INDEX phoenix_kit_users_uuid_idx ON __SCHEMA__.phoenix_kit_users USING btree (uuid);