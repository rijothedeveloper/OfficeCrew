-- migrate:up

-- pgvector for similarity search over knowledge items and approved examples (doc 02).
-- IF NOT EXISTS: on Cloud SQL the extension may already have been enabled by an admin.
CREATE EXTENSION IF NOT EXISTS vector;

-- migrate:down

DROP EXTENSION IF EXISTS vector;
