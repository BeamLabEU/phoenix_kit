-- Generated V243 reference: the sitemap's master copy in the database.
ALTER TABLE ONLY __SCHEMA__.phoenix_kit_sitemap_blobs
    ADD CONSTRAINT phoenix_kit_sitemap_blobs_pkey PRIMARY KEY (uuid);

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_sitemap_blobs ALTER COLUMN body SET STORAGE EXTERNAL;

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_sitemap_files
    ADD CONSTRAINT phoenix_kit_sitemap_files_content_hash_fkey FOREIGN KEY (content_hash) REFERENCES __SCHEMA__.phoenix_kit_sitemap_blobs(content_hash) ON DELETE RESTRICT;

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_sitemap_files
    ADD CONSTRAINT phoenix_kit_sitemap_files_generation_uuid_fkey FOREIGN KEY (generation_uuid) REFERENCES __SCHEMA__.phoenix_kit_sitemap_generations(uuid) ON DELETE CASCADE;

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_sitemap_files
    ADD CONSTRAINT phoenix_kit_sitemap_files_pkey PRIMARY KEY (uuid);

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_sitemap_generations
    ADD CONSTRAINT phoenix_kit_sitemap_generations_pkey PRIMARY KEY (uuid);

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_sitemap_published
    ADD CONSTRAINT phoenix_kit_sitemap_published_generation_uuid_fkey FOREIGN KEY (generation_uuid) REFERENCES __SCHEMA__.phoenix_kit_sitemap_generations(uuid) ON DELETE RESTRICT;

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_sitemap_published
    ADD CONSTRAINT phoenix_kit_sitemap_published_pkey PRIMARY KEY (uuid);

CREATE INDEX phoenix_kit_sitemap_files_content_hash_index ON __SCHEMA__.phoenix_kit_sitemap_files USING btree (content_hash);

CREATE INDEX phoenix_kit_sitemap_generations_status_index ON __SCHEMA__.phoenix_kit_sitemap_generations USING btree (status);

CREATE INDEX phoenix_kit_sitemap_published_generation_uuid_index ON __SCHEMA__.phoenix_kit_sitemap_published USING btree (generation_uuid);

CREATE TABLE __SCHEMA__.phoenix_kit_sitemap_blobs (
    uuid uuid DEFAULT __SCHEMA__.uuid_generate_v7() NOT NULL,
    content_hash character varying(64) NOT NULL,
    body bytea NOT NULL,
    byte_size bigint NOT NULL,
    inserted_at timestamp(0) without time zone DEFAULT now() NOT NULL,
    touched_at timestamp(0) without time zone DEFAULT now() NOT NULL
);

CREATE TABLE __SCHEMA__.phoenix_kit_sitemap_files (
    uuid uuid DEFAULT __SCHEMA__.uuid_generate_v7() NOT NULL,
    generation_uuid uuid NOT NULL,
    host character varying(255) DEFAULT ''::character varying NOT NULL,
    name character varying(255) NOT NULL,
    content_hash character varying(64) NOT NULL,
    byte_size bigint NOT NULL,
    url_count integer DEFAULT 0 NOT NULL,
    inserted_at timestamp(0) without time zone DEFAULT now() NOT NULL
);

CREATE TABLE __SCHEMA__.phoenix_kit_sitemap_generations (
    uuid uuid DEFAULT __SCHEMA__.uuid_generate_v7() NOT NULL,
    status character varying(20) DEFAULT 'building'::character varying NOT NULL,
    url_count integer DEFAULT 0 NOT NULL,
    file_count integer DEFAULT 0 NOT NULL,
    error text,
    metadata jsonb DEFAULT '{}'::jsonb NOT NULL,
    started_at timestamp(0) without time zone DEFAULT now() NOT NULL,
    finished_at timestamp(0) without time zone,
    published_at timestamp(0) without time zone,
    superseded_at timestamp(0) without time zone,
    CONSTRAINT phoenix_kit_sitemap_generations_status_check CHECK (((status)::text = ANY ((ARRAY['building'::character varying, 'published'::character varying, 'superseded'::character varying, 'failed'::character varying])::text[])))
);

CREATE TABLE __SCHEMA__.phoenix_kit_sitemap_published (
    uuid uuid DEFAULT __SCHEMA__.uuid_generate_v7() NOT NULL,
    host character varying(255) NOT NULL,
    generation_uuid uuid NOT NULL,
    published_at timestamp(0) without time zone DEFAULT now() NOT NULL
);

CREATE UNIQUE INDEX phoenix_kit_sitemap_blobs_content_hash_index ON __SCHEMA__.phoenix_kit_sitemap_blobs USING btree (content_hash);

CREATE UNIQUE INDEX phoenix_kit_sitemap_files_generation_host_name_index ON __SCHEMA__.phoenix_kit_sitemap_files USING btree (generation_uuid, host, name);

CREATE UNIQUE INDEX phoenix_kit_sitemap_published_host_index ON __SCHEMA__.phoenix_kit_sitemap_published USING btree (host);