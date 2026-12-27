-- Generated V243 reference: the digest recipients of fanned-out activity.
ALTER TABLE ONLY __SCHEMA__.phoenix_kit_activity_recipients
    ADD CONSTRAINT phoenix_kit_activity_recipients_activity_uuid_fkey FOREIGN KEY (activity_uuid) REFERENCES __SCHEMA__.phoenix_kit_activities(uuid) ON DELETE CASCADE;

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_activity_recipients
    ADD CONSTRAINT phoenix_kit_activity_recipients_pkey PRIMARY KEY (uuid);

ALTER TABLE ONLY __SCHEMA__.phoenix_kit_activity_recipients
    ADD CONSTRAINT phoenix_kit_activity_recipients_user_uuid_fkey FOREIGN KEY (user_uuid) REFERENCES __SCHEMA__.phoenix_kit_users(uuid) ON DELETE CASCADE;

CREATE INDEX phoenix_kit_activity_recipients_user_channel_index ON __SCHEMA__.phoenix_kit_activity_recipients USING btree (user_uuid, channel, inserted_at);

CREATE TABLE __SCHEMA__.phoenix_kit_activity_recipients (
    uuid uuid DEFAULT __SCHEMA__.uuid_generate_v7() NOT NULL,
    activity_uuid uuid NOT NULL,
    user_uuid uuid NOT NULL,
    channel character varying(100) NOT NULL,
    inserted_at timestamp(0) without time zone DEFAULT now() NOT NULL
);

CREATE UNIQUE INDEX phoenix_kit_activity_recipients_unique_index ON __SCHEMA__.phoenix_kit_activity_recipients USING btree (activity_uuid, user_uuid, channel);