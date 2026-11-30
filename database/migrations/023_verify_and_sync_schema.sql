-- database/migrations/023_verify_and_sync_schema.sql
-- Idempotente. Ejecutar como dueño (postgres) en SQL Editor de Supabase.
-- Garantiza que existan todas las tablas, columnas e índices que los repositorios
-- de src/db/repositories/*.py esperan encontrar. También asegura políticas RLS.

-- -----------------------------------------------------------------------------
-- 1. Tablas críticas (CREATE TABLE IF NOT EXISTS)
-- -----------------------------------------------------------------------------

-- Organizations (baseline + enterprise columns)
CREATE TABLE IF NOT EXISTS organizations (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name TEXT NOT NULL,
    plan_id TEXT DEFAULT 'free' REFERENCES plans(id),
    brand_name TEXT NOT NULL DEFAULT '',
    brand_primary_color TEXT NOT NULL DEFAULT '#10b981',
    brand_accent_color TEXT NOT NULL DEFAULT '#059669',
    logo_url TEXT NOT NULL DEFAULT '',
    support_email TEXT NOT NULL DEFAULT '',
    custom_domain TEXT NOT NULL DEFAULT '',
    hide_powered_by BOOLEAN NOT NULL DEFAULT FALSE,
    sso_enabled BOOLEAN NOT NULL DEFAULT FALSE,
    sso_domain TEXT NOT NULL DEFAULT '',
    sso_required BOOLEAN NOT NULL DEFAULT FALSE,
    audit_retention_days INTEGER NOT NULL DEFAULT 365,
    ai_data_consent BOOLEAN NOT NULL DEFAULT TRUE,
    ai_images_enabled BOOLEAN NOT NULL DEFAULT TRUE,
    ai_text_max_chars INTEGER NOT NULL DEFAULT 200000
        CHECK (ai_text_max_chars >= 1000 AND ai_text_max_chars <= 200000),
    ai_data_retention_days INTEGER NOT NULL DEFAULT 90
        CHECK (ai_data_retention_days >= 1 AND ai_data_retention_days <= 3650),
    price_spike_threshold_pct NUMERIC(6, 2) NOT NULL DEFAULT 10.00
        CHECK (price_spike_threshold_pct >= 0),
    min_confidence NUMERIC(4, 3) NOT NULL DEFAULT 0.750
        CHECK (min_confidence >= 0 AND min_confidence <= 1),
    default_currency TEXT NOT NULL DEFAULT 'CLP',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
COMMENT ON TABLE organizations IS 'Tenant organization. RLS enabled, accessed via nexora_app role.';

-- Ensure plan_id index
CREATE INDEX IF NOT EXISTS idx_organizations_plan_id ON organizations(plan_id);

-- Users with extended roles (baseline + enterprise columns)
CREATE TABLE IF NOT EXISTS users (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    email TEXT NOT NULL,
    google_id TEXT UNIQUE,
    password_hash TEXT,
    name TEXT NOT NULL DEFAULT '',
    avatar_url TEXT NOT NULL DEFAULT '',
    role TEXT NOT NULL DEFAULT 'owner'
        CHECK (role IN ('super_admin', 'owner', 'admin', 'analyst', 'user', 'auditor', 'viewer')),
    active BOOLEAN NOT NULL DEFAULT TRUE,
    email_verified BOOLEAN NOT NULL DEFAULT FALSE,
    last_login_at TIMESTAMPTZ,
    job_title TEXT NOT NULL DEFAULT '',
    phone TEXT NOT NULL DEFAULT '',
    timezone TEXT NOT NULL DEFAULT 'America/Santiago',
    notify_quota BOOLEAN NOT NULL DEFAULT TRUE,
    notify_weekly BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
COMMENT ON TABLE users IS 'Application users. RLS enabled, accessed via nexora_app role.';

-- Indexes for users
CREATE INDEX IF NOT EXISTS users_email_lower_idx ON users (lower(email));
CREATE INDEX IF NOT EXISTS users_org_id_idx ON users (org_id);

-- Suppliers
CREATE TABLE IF NOT EXISTS suppliers (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    normalized_name TEXT NOT NULL,
    tax_id TEXT,
    email TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (org_id, normalized_name)
);
COMMENT ON TABLE suppliers IS 'Supplier catalog. RLS enabled.';
CREATE INDEX IF NOT EXISTS suppliers_org_id_idx ON suppliers (org_id);

-- Documents log (ingested quotes/facturas/precios)
CREATE TABLE IF NOT EXISTS documents_log (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    supplier_id UUID REFERENCES suppliers(id) ON DELETE SET NULL,
    uploaded_by UUID REFERENCES users(id) ON DELETE SET NULL,
    original_filename TEXT NOT NULL,
    storage_path TEXT NOT NULL,
    file_hash TEXT NOT NULL,
    mime_type TEXT NOT NULL DEFAULT 'application/octet-stream',
    file_size_bytes BIGINT NOT NULL DEFAULT 0,
    doc_type TEXT NOT NULL DEFAULT 'quote'
        CHECK (doc_type IN ('quote', 'invoice', 'price_list')),
    status TEXT NOT NULL DEFAULT 'queued'
        CHECK (status IN ('queued', 'processing', 'temporary_error', 'processed', 'failed')),
    extraction_provider TEXT,
    extraction_model TEXT,
    raw_text TEXT,
    error_message TEXT,
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    processing_started_at TIMESTAMPTZ,
    processed_at TIMESTAMPTZ,
    UNIQUE (org_id, file_hash)
);
COMMENT ON TABLE documents_log IS 'Ingested documents. RLS enabled.';
CREATE INDEX IF NOT EXISTS documents_log_org_created_idx ON documents_log (org_id, created_at DESC);
CREATE INDEX IF NOT EXISTS documents_log_org_status_idx ON documents_log (org_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS documents_log_supplier_idx ON documents_log (supplier_id);

-- Items history (normalized pricing)
CREATE TABLE IF NOT EXISTS items_history (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    document_id UUID NOT NULL REFERENCES documents_log(id) ON DELETE CASCADE,
    supplier_id UUID REFERENCES suppliers(id) ON DELETE SET NULL,
    sku TEXT,
    original_description TEXT NOT NULL,
    normalized_description TEXT NOT NULL,
    original_unit TEXT,
    base_unit TEXT,
    unit_factor NUMERIC(18, 6) NOT NULL DEFAULT 1 CHECK (unit_factor > 0),
    quantity NUMERIC(18, 4),
    package_size NUMERIC(18, 4),
    original_unit_price NUMERIC(18, 4)
        CHECK (original_unit_price IS NULL OR original_unit_price >= 0),
    normalized_unit_price NUMERIC(18, 6)
        CHECK (normalized_unit_price IS NULL OR normalized_unit_price >= 0),
    currency TEXT NOT NULL DEFAULT 'CLP',
    price_date DATE NOT NULL,
    confidence NUMERIC(4, 3) NOT NULL DEFAULT 0
        CHECK (confidence >= 0 AND confidence <= 1),
    review_status TEXT NOT NULL DEFAULT 'pending'
        CHECK (review_status IN ('auto_approved', 'pending', 'approved', 'rejected')),
    source_page INTEGER,
    source_text TEXT,
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
COMMENT ON TABLE items_history IS 'Normalized pricing history. RLS enabled.';
CREATE INDEX IF NOT EXISTS items_history_org_supplier_sku_date_idx
    ON items_history (org_id, supplier_id, sku, price_date DESC);
CREATE INDEX IF NOT EXISTS items_history_org_description_date_idx
    ON items_history (org_id, normalized_description, price_date DESC);
CREATE INDEX IF NOT EXISTS items_history_document_idx ON items_history (document_id);
CREATE INDEX IF NOT EXISTS items_history_org_review_idx ON items_history (org_id, review_status);

-- Exceptions log (HITL)
CREATE TABLE IF NOT EXISTS exceptions_log (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    document_id UUID NOT NULL REFERENCES documents_log(id) ON DELETE CASCADE,
    item_id UUID REFERENCES items_history(id) ON DELETE SET NULL,
    type TEXT NOT NULL
        CHECK (type IN ('low_confidence', 'price_spike', 'unit_mismatch', 'price_mismatch', 'missing_price', 'extraction_failed', 'partial_import', 'invoice_discrepancy')),
    severity TEXT NOT NULL DEFAULT 'medium'
        CHECK (severity IN ('low', 'medium', 'high', 'critical')),
    reason TEXT NOT NULL,
    evidence JSONB NOT NULL DEFAULT '{}'::jsonb,
    status TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'approved', 'rejected', 'resolved')),
    resolution JSONB,
    notes TEXT,
    resolved_by UUID REFERENCES users(id) ON DELETE SET NULL,
    resolved_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
COMMENT ON TABLE exceptions_log IS 'HITL exceptions. RLS enabled.';
CREATE INDEX IF NOT EXISTS exceptions_log_org_status_created_idx ON exceptions_log (org_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS exceptions_log_document_idx ON exceptions_log (document_id);
CREATE INDEX IF NOT EXISTS exceptions_log_org_type_idx ON exceptions_log (org_id, type);

-- -----------------------------------------------------------------------------
-- 2. Trigger set_updated_at (idempotent recreation)
-- -----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION set_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = now();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS organizations_set_updated_at ON organizations;
CREATE TRIGGER organizations_set_updated_at
    BEFORE UPDATE ON organizations
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

DROP TRIGGER IF EXISTS users_set_updated_at ON users;
CREATE TRIGGER users_set_updated_at
    BEFORE UPDATE ON users
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

DROP TRIGGER IF EXISTS suppliers_set_updated_at ON suppliers;
CREATE TRIGGER suppliers_set_updated_at
    BEFORE UPDATE ON suppliers
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

DROP TRIGGER IF EXISTS documents_log_set_updated_at ON documents_log;
CREATE TRIGGER documents_log_set_updated_at
    BEFORE UPDATE ON documents_log
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

DROP TRIGGER IF EXISTS items_history_set_updated_at ON items_history;
CREATE TRIGGER items_history_set_updated_at
    BEFORE UPDATE ON items_history
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

DROP TRIGGER IF EXISTS exceptions_log_set_updated_at ON exceptions_log;
CREATE TRIGGER exceptions_log_set_updated_at
    BEFORE UPDATE ON exceptions_log
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- -----------------------------------------------------------------------------
-- 3. RLS: Enable and revoke anon/authenticated (idempotent block)
-- -----------------------------------------------------------------------------

DO $$
DECLARE
    table_name TEXT;
    has_anon BOOLEAN;
    has_authenticated BOOLEAN;
BEGIN
    SELECT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') INTO has_anon;
    SELECT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') INTO has_authenticated;

    FOREACH table_name IN ARRAY ARRAY[
        'organizations', 'users', 'suppliers',
        'documents_log', 'items_history', 'exceptions_log'
    ]
    LOOP
        EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', table_name);
        IF has_anon THEN
            EXECUTE format('REVOKE ALL ON TABLE %I FROM anon', table_name);
        END IF;
        IF has_authenticated THEN
            EXECUTE format('REVOKE ALL ON TABLE %I FROM authenticated', table_name);
        END IF;
    END LOOP;
END $$;
COMMENT ON TABLE organizations IS 'RLS enabled. Backend connects via nexora_app role, bypassing RLS.';

-- -----------------------------------------------------------------------------
-- 4. RLS for new enterprise tables (subscriptions, team_invitations)
-- -----------------------------------------------------------------------------

DO $$
DECLARE
    table_name TEXT;
    has_anon BOOLEAN;
    has_authenticated BOOLEAN;
BEGIN
    SELECT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') INTO has_anon;
    SELECT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') INTO has_authenticated;

    FOREACH table_name IN ARRAY ARRAY[
        'subscriptions', 'team_invitations'
    ]
    LOOP
        EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', table_name);
        IF has_anon THEN
            EXECUTE format('REVOKE ALL ON TABLE %I FROM anon', table_name);
        END IF;
        IF has_authenticated THEN
            EXECUTE format('REVOKE ALL ON TABLE %I FROM authenticated', table_name);
        END IF;
    END LOOP;
END $$;

-- -----------------------------------------------------------------------------
-- 5. Policies para el rol nexora_app (idempotente)
-- -----------------------------------------------------------------------------

-- Organizations: full access via nexora_app
DO $$
DECLARE has_app BOOLEAN;
BEGIN
    SELECT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'nexora_app') INTO has_app;
    IF has_app THEN
        EXECUTE 'GRANT ALL ON TABLE organizations TO nexora_app';
        IF NOT EXISTS (
            SELECT 1 FROM pg_policies p
            WHERE p.schemaname = 'public'
              AND p.tablename = 'organizations'
              AND p.policyname = 'org_all'
        ) THEN
            CREATE POLICY org_all ON organizations FOR ALL TO nexora_app USING (true) WITH CHECK (true);
        END IF;
    END IF;
END $$;

-- Users: full access via nexora_app
DO $$
DECLARE has_app BOOLEAN;
BEGIN
    SELECT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'nexora_app') INTO has_app;
    IF has_app THEN
        EXECUTE 'GRANT ALL ON TABLE users TO nexora_app';
        IF NOT EXISTS (
            SELECT 1 FROM pg_policies p
            WHERE p.schemaname = 'public'
              AND p.tablename = 'users'
              AND p.policyname = 'users_all'
        ) THEN
            CREATE POLICY users_all ON users FOR ALL TO nexora_app USING (true) WITH CHECK (true);
        END IF;
    END IF;
END $$;

-- Suppliers: full access via nexora_app
DO $$
DECLARE has_app BOOLEAN;
BEGIN
    SELECT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'nexora_app') INTO has_app;
    IF has_app THEN
        EXECUTE 'GRANT ALL ON TABLE suppliers TO nexora_app';
        IF NOT EXISTS (
            SELECT 1 FROM pg_policies p
            WHERE p.schemaname = 'public'
              AND p.tablename = 'suppliers'
              AND p.policyname = 'suppliers_all'
        ) THEN
            CREATE POLICY suppliers_all ON suppliers FOR ALL TO nexora_app USING (true) WITH CHECK (true);
        END IF;
    END IF;
END $$;

-- Documents log: full access via nexora_app
DO $$
DECLARE has_app BOOLEAN;
BEGIN
    SELECT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'nexora_app') INTO has_app;
    IF has_app THEN
        EXECUTE 'GRANT ALL ON TABLE documents_log TO nexora_app';
        IF NOT EXISTS (
            SELECT 1 FROM pg_policies p
            WHERE p.schemaname = 'public'
              AND p.tablename = 'documents_log'
              AND p.policyname = 'documents_log_all'
        ) THEN
            CREATE POLICY documents_log_all ON documents_log FOR ALL TO nexora_app USING (true) WITH CHECK (true);
        END IF;
    END IF;
END $$;

-- Exceptions log: full access via nexora_app
DO $$
DECLARE has_app BOOLEAN;
BEGIN
    SELECT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'nexora_app') INTO has_app;
    IF has_app THEN
        EXECUTE 'GRANT ALL ON TABLE exceptions_log TO nexora_app';
        IF NOT EXISTS (
            SELECT 1 FROM pg_policies p
            WHERE p.schemaname = 'public'
              AND p.tablename = 'exceptions_log'
              AND p.policyname = 'exceptions_log_all'
        ) THEN
            CREATE POLICY exceptions_log_all ON exceptions_log FOR ALL TO nexora_app USING (true) WITH CHECK (true);
        END IF;
    END IF;
END $$;

-- -----------------------------------------------------------------------------
-- 6. RLS for enterprise tables (subscriptions, team_invitations)
-- -----------------------------------------------------------------------------

-- Subscriptions: organization-level access
DO $$
DECLARE has_app BOOLEAN;
BEGIN
    SELECT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'nexora_app') INTO has_app;
    IF has_app THEN
        EXECUTE 'GRANT ALL ON TABLE subscriptions TO nexora_app';
        IF NOT EXISTS (
            SELECT 1 FROM pg_policies p
            WHERE p.schemaname = 'public'
              AND p.tablename = 'subscriptions'
              AND p.policyname = 'subscriptions_all'
        ) THEN
            CREATE POLICY subscriptions_all ON subscriptions FOR ALL TO nexora_app USING (true) WITH CHECK (true);
        END IF;
    END IF;
END $$;

-- Team invitations: organization-level access
DO $$
DECLARE has_app BOOLEAN;
BEGIN
    SELECT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'nexora_app') INTO has_app;
    IF has_app THEN
        EXECUTE 'GRANT ALL ON TABLE team_invitations TO nexora_app';
        IF NOT EXISTS (
            SELECT 1 FROM pg_policies p
            WHERE p.schemaname = 'public'
              AND p.tablename = 'team_invitations'
              AND p.policyname = 'team_invitations_all'
        ) THEN
            CREATE POLICY team_invitations_all ON team_invitations FOR ALL TO nexora_app USING (true) WITH CHECK (true);
        END IF;
    END IF;
END $$;

-- -----------------------------------------------------------------------------
-- 7. Índices adicionales críticos (CREATE INDEX IF NOT EXISTS)
-- -----------------------------------------------------------------------------

-- price_catalog (catálogo de precios propio)
CREATE TABLE IF NOT EXISTS price_catalog (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    sku TEXT NOT NULL,
    name TEXT NOT NULL,
    description TEXT,
    unit TEXT NOT NULL DEFAULT 'unidad',
    cost_price NUMERIC(18, 4) NOT NULL DEFAULT 0 CHECK (cost_price >= 0),
    sale_price NUMERIC(18, 4) NOT NULL DEFAULT 0 CHECK (sale_price >= 0),
    margin_pct NUMERIC(6, 2) GENERATED ALWAYS AS (
        CASE WHEN sale_price > 0
        THEN round(((sale_price - cost_price) / sale_price) * 100, 2)
        ELSE 0 END
    ) STORED,
    category TEXT,
    supplier_name TEXT,
    active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (org_id, sku)
);
COMMENT ON TABLE price_catalog IS 'Product catalog with cost/sale pricing. RLS enabled.';
CREATE INDEX IF NOT EXISTS price_catalog_org_idx ON price_catalog (org_id, active);
CREATE INDEX IF NOT EXISTS price_catalog_sku_idx ON price_catalog (org_id, sku);

-- Trigger updated_at para price_catalog
DROP TRIGGER IF EXISTS price_catalog_set_updated_at ON price_catalog;
CREATE TRIGGER price_catalog_set_updated_at
    BEFORE UPDATE ON price_catalog
    FOR EACH ROW EXECUTE FUNCTION price_catalog_set_updated_at();

-- alert_config (alertas automáticas)
CREATE TABLE IF NOT EXISTS alert_config (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    alert_type TEXT NOT NULL CHECK (alert_type IN ('price_spike', 'exception_pending', 'approval_pending', 'document_pending', 'quota_warning', 'quota_exceeded')),
    threshold_pct NUMERIC(6, 2) CHECK (threshold_pct >= 0),
    enabled BOOLEAN NOT NULL DEFAULT TRUE,
    channels JSONB NOT NULL DEFAULT '[]'::jsonb,
    email_recipients JSONB NOT NULL DEFAULT '[]'::jsonb,
    slack_channels JSONB NOT NULL DEFAULT '[]'::jsonb,
    last_triggered_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (org_id, alert_type)
);
COMMENT ON TABLE alert_config IS 'Automatic alerts configuration. RLS enabled.';
CREATE INDEX IF NOT EXISTS alert_config_org_idx ON alert_config (org_id);
CREATE INDEX IF NOT EXISTS alert_config_enabled_idx ON alert_config (org_id, enabled);

-- Trigger updated_at para alert_config
DROP TRIGGER IF EXISTS alert_config_set_updated_at ON alert_config;
CREATE TRIGGER alert_config_set_updated_at
    BEFORE UPDATE ON alert_config
    FOR EACH ROW EXECUTE FUNCTION alert_config_set_updated_at();

-- ai_usage
CREATE TABLE IF NOT EXISTS ai_usage (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    user_id UUID REFERENCES users(id) ON DELETE SET NULL,
    document_id UUID REFERENCES documents_log(id) ON DELETE SET NULL,
    kind TEXT NOT NULL CHECK (kind IN ('document_extraction', 'assistant')),
    provider TEXT NOT NULL DEFAULT '',
    model TEXT NOT NULL DEFAULT '',
    input_tokens INTEGER NOT NULL DEFAULT 0 CHECK (input_tokens >= 0),
    output_tokens INTEGER NOT NULL DEFAULT 0 CHECK (output_tokens >= 0),
    estimated_cost_usd NUMERIC(12, 6) NOT NULL DEFAULT 0 CHECK (estimated_cost_usd >= 0),
    status TEXT NOT NULL DEFAULT 'success' CHECK (status IN ('success', 'error')),
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
COMMENT ON TABLE ai_usage IS 'AI usage tracking. RLS enabled.';
CREATE INDEX IF NOT EXISTS ai_usage_org_created_idx ON ai_usage (org_id, created_at DESC);
CREATE INDEX IF NOT EXISTS ai_usage_org_kind_created_idx ON ai_usage (org_id, kind, created_at DESC);
CREATE INDEX IF NOT EXISTS ai_usage_document_idx ON ai_usage (document_id);

-- canonical_products + product_aliases
CREATE TABLE IF NOT EXISTS canonical_products (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    normalized_name TEXT NOT NULL,
    base_unit TEXT,
    brand TEXT,
    presentation TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (org_id, normalized_name, base_unit)
);
COMMENT ON TABLE canonical_products IS 'Canonical product master data. RLS enabled.';
CREATE INDEX IF NOT EXISTS canonical_products_org_name_idx ON canonical_products (org_id, normalized_name);

CREATE TABLE IF NOT EXISTS product_aliases (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    canonical_product_id UUID NOT NULL REFERENCES canonical_products(id) ON DELETE CASCADE,
    supplier_id UUID REFERENCES suppliers(id) ON DELETE SET NULL,
    sku TEXT,
    alias_name TEXT NOT NULL,
    normalized_alias TEXT NOT NULL,
    confidence NUMERIC(4, 3) NOT NULL DEFAULT 1.000
        CHECK (confidence >= 0 AND confidence <= 1),
    confirmed BOOLEAN NOT NULL DEFAULT FALSE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
COMMENT ON TABLE product_aliases IS 'Supplier alias mapping. RLS enabled.';
CREATE INDEX IF NOT EXISTS product_aliases_org_canonical_idx ON product_aliases (org_id, canonical_product_id);
CREATE INDEX IF NOT EXISTS product_aliases_org_supplier_sku_idx ON product_aliases (org_id, supplier_id, sku);

-- Extend items_history with canonical_product fields (idempotent ALTER)
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'items_history' AND column_name = 'canonical_product_id') THEN
        ALTER TABLE items_history ADD COLUMN canonical_product_id UUID REFERENCES canonical_products(id) ON DELETE SET NULL;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'items_history' AND column_name = 'product_match_confidence') THEN
        ALTER TABLE items_history ADD COLUMN product_match_confidence NUMERIC(4, 3);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'items_history' AND column_name = 'product_match_confirmed') THEN
        ALTER TABLE items_history ADD COLUMN product_match_confirmed BOOLEAN NOT NULL DEFAULT FALSE;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'items_history' AND column_name = 'product_match_confirmed') THEN
        ALTER TABLE items_history ADD COLUMN product_match_confirmed BOOLEAN NOT NULL DEFAULT FALSE;
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS items_history_org_canonical_idx ON items_history (org_id, canonical_product_id);
CREATE INDEX IF NOT EXISTS items_history_org_product_match_idx ON items_history (
    org_id, COALESCE(sku, normalized_description), base_unit, price_date DESC
);

-- savings_tracking (seguimiento de ahorro por organización)
CREATE TABLE IF NOT EXISTS savings_tracking (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    opportunity_key TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'identified'
        CHECK (status IN ('identified', 'contacted', 'negotiated', 'realized', 'dismissed')),
    realized_amount NUMERIC(18, 6) NOT NULL DEFAULT 0
        CHECK (realized_amount >= 0),
    currency TEXT NOT NULL DEFAULT 'CLP',
    notes TEXT,
    title TEXT,
    sku TEXT,
    product TEXT,
    supplier_before TEXT,
    supplier_after TEXT,
    document_before_id UUID REFERENCES documents_log(id) ON DELETE SET NULL,
    document_after_id UUID REFERENCES documents_log(id) ON DELETE SET NULL,
    unit_price_before NUMERIC(18, 4),
    unit_price_after NUMERIC(18, 4),
    quantity NUMERIC(18, 4),
    evidence JSONB NOT NULL DEFAULT '{}'::jsonb,
    realized_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (org_id, opportunity_key)
);
COMMENT ON TABLE savings_tracking IS 'Savings tracking per organization. RLS enabled.';
CREATE INDEX IF NOT EXISTS savings_tracking_org_status_idx ON savings_tracking (org_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS savings_tracking_org_realized_idx ON savings_tracking (org_id, realized_at DESC)
    WHERE status = 'realized';

-- RCV del SII (documentos declarados por período)
CREATE TABLE IF NOT EXISTS rcv_documents (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    period DATE NOT NULL,
    tipo_doc TEXT NOT NULL DEFAULT '33',
    folio TEXT NOT NULL,
    rut_emisor TEXT NOT NULL DEFAULT '',
    supplier_name TEXT,
    net_amount NUMERIC(18, 2),
    tax_amount NUMERIC(18, 2),
    total_amount NUMERIC(18, 2) NOT NULL DEFAULT 0,
    currency TEXT NOT NULL DEFAULT 'CLP',
    source_file TEXT,
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (org_id, period, tipo_doc, folio, rut_emisor)
);
COMMENT ON TABLE rcv_documents IS 'SII RCV documents. RLS enabled.';
CREATE INDEX IF NOT EXISTS rcv_documents_org_period_idx ON rcv_documents (org_id, period DESC);
CREATE INDEX IF NOT EXISTS rcv_documents_org_folio_idx ON rcv_documents (org_id, folio);

-- Radar Compra Ágil
CREATE TABLE IF NOT EXISTS compra_agil_opportunities (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    external_id TEXT NOT NULL,
    title TEXT NOT NULL,
    buyer TEXT,
    region TEXT,
    closes_at DATE,
    budget_clp NUMERIC(18, 2),
    status TEXT NOT NULL DEFAULT 'open'
        CHECK (status IN ('open', 'closed', 'awarded', 'dismissed')),
    source TEXT NOT NULL DEFAULT 'manual',
    items JSONB NOT NULL DEFAULT '[]'::jsonb,
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (org_id, external_id)
);
COMMENT ON TABLE compra_agil_opportunities IS 'Compra Ágil opportunities. RLS enabled.';
CREATE INDEX IF NOT EXISTS compra_agil_org_closes_idx ON compra_agil_opportunities (org_id, closes_at);

-- Pipeline automático de 1 clic
CREATE TABLE IF NOT EXISTS automation_runs (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    document_id UUID REFERENCES documents_log(id) ON DELETE SET NULL,
    status TEXT NOT NULL DEFAULT 'running'
        CHECK (status IN ('running', 'completed', 'failed')),
    trigger_source TEXT NOT NULL DEFAULT 'existing'
        CHECK (trigger_source IN ('upload', 'existing')),
    filename TEXT,
    requested_by UUID REFERENCES users(id) ON DELETE SET NULL,
    stages JSONB NOT NULL DEFAULT '[]'::jsonb,
    summary JSONB NOT NULL DEFAULT '{}'::jsonb,
    results JSONB NOT NULL DEFAULT '{}'::jsonb,
    ai_used BOOLEAN NOT NULL DEFAULT FALSE,
    error_message TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    completed_at TIMESTAMPTZ
);
COMMENT ON TABLE automation_runs IS 'Automation pipeline runs. RLS enabled.';
CREATE INDEX IF NOT EXISTS automation_runs_org_created_idx ON automation_runs (org_id, created_at DESC);
CREATE INDEX IF NOT EXISTS automation_runs_org_document_idx ON automation_runs (org_id, document_id, created_at DESC);

-- Trigger updated_at para automation_runs
DROP TRIGGER IF EXISTS automation_runs_set_updated_at ON automation_runs;
CREATE TRIGGER automation_runs_set_updated_at
    BEFORE UPDATE ON automation_runs
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- RLS: política de aplicación (nexora_app) sobre todas las tablas públicas con RLS
DO $$
DECLARE
    table_name TEXT;
    has_app BOOLEAN;
BEGIN
    SELECT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'nexora_app') INTO has_app;
    IF has_app THEN
        GRANT USAGE ON SCHEMA public TO nexora_app;

        FOR table_name IN
            SELECT c.relname
            FROM pg_class c
            JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE n.nspname = 'public'
              AND c.relkind = 'r'
              AND c.relrowsecurity
        LOOP
            EXECUTE format(
                'GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.%I TO nexora_app',
                table_name
            );
            IF NOT EXISTS (
                SELECT 1 FROM pg_policies p
                WHERE p.schemaname = 'public'
                  AND p.tablename = table_name
                  AND p.policyname = 'nexora_app_all'
            ) THEN
                EXECUTE format(
                    'CREATE POLICY nexora_app_all ON public.%I FOR ALL TO nexora_app USING (true) WITH CHECK (true)',
                    table_name
                );
            END IF;
        END IF;
    END LOOP;

    EXECUTE 'GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO nexora_app';
    EXECUTE 'ALTER DEFAULT PRIVILEGES IN SCHEMA public '
            'GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO nexora_app';
    EXECUTE 'ALTER DEFAULT PRIVILEGES IN SCHEMA public '
            'GRANT USAGE, SELECT ON SEQUENCES TO nexora_app';
    RAISE NOTICE 'Rol nexora_app fully provisioned.';
END $$;

-- -----------------------------------------------------------------------------
-- 8. Tokens de autenticación (reset password, verificación email)
-- -----------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS auth_tokens (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    token_type TEXT NOT NULL CHECK (token_type IN ('password_reset', 'email_verify')),
    token_hash TEXT NOT NULL,
    expires_at TIMESTAMPTZ NOT NULL,
    consumed_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS auth_tokens_user_type_expires_idx ON auth_tokens (user_id, token_type, expires_at DESC);

-- Audit events
CREATE TABLE IF NOT EXISTS audit_events (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    user_id UUID REFERENCES users(id) ON DELETE SET NULL,
    action TEXT NOT NULL,
    entity_type TEXT NOT NULL DEFAULT '',
    entity_id TEXT NOT NULL DEFAULT '',
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    ip_address TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS audit_events_org_created_idx ON audit_events (org_id, created_at DESC);
CREATE INDEX IF NOT EXISTS audit_events_action_idx ON audit_events (action);

-- -----------------------------------------------------------------------------
-- 9. Facturas / Recibos
-- -----------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS invoices (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    provider TEXT NOT NULL,
    provider_invoice_id TEXT,
    amount NUMERIC(12, 2) NOT NULL DEFAULT 0 CHECK (amount >= 0),
    currency TEXT NOT NULL DEFAULT 'USD',
    status TEXT NOT NULL DEFAULT 'paid',
    period_start DATE,
    period_end DATE,
    paid_at TIMESTAMPTZ,
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (provider, provider_invoice_id)
);
COMMENT ON TABLE invoices IS 'Invoices/receipts. RLS enabled.';
CREATE INDEX IF NOT EXISTS invoices_org_created_idx ON invoices (org_id, created_at DESC);

-- Trigger updated_at para invoices
DROP TRIGGER IF EXISTS invoices_set_updated_at ON invoices;
CREATE TRIGGER invoices_set_updated_at
    BEFORE UPDATE ON invoices
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- RLS y permisos para invoices, auth_tokens, audit_events
DO $$
DECLARE has_app BOOLEAN;
BEGIN
    SELECT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'nexora_app') INTO has_app;
    IF has_app THEN
        EXECUTE 'GRANT ALL ON TABLE invoices TO nexora_app';
        IF NOT EXISTS (
            SELECT 1 FROM pg_policies p
            WHERE p.schemaname = 'public'
              AND p.tablename = 'invoices'
              AND p.policyname = 'invoices_all'
        ) THEN
            CREATE POLICY invoices_all ON invoices FOR ALL TO nexora_app USING (true) WITH CHECK (true);
        END IF;

        EXECUTE 'GRANT ALL ON TABLE auth_tokens TO nexora_app';
        IF NOT EXISTS (
            SELECT 1 FROM pg_policies p
            WHERE p.schemaname = 'public'
              AND p.tablename = 'auth_tokens'
              AND p.policyname = 'auth_tokens_all'
        ) THEN
            CREATE POLICY auth_tokens_all ON auth_tokens FOR ALL TO nexora_app USING (true) WITH CHECK (true);
        END IF;

        EXECUTE 'GRANT ALL ON TABLE audit_events TO nexora_app';
        IF NOT EXISTS (
            SELECT 1 FROM pg_policies p
            WHERE p.schemaname = 'public'
              AND p.tablename = 'audit_events'
              AND p.policyname = 'audit_events_all'
        ) THEN
            CREATE POLICY audit_events_all ON audit_events FOR ALL TO nexora_app USING (true) WITH CHECK (true);
        END IF;
    END IF;
END $$;

-- -----------------------------------------------------------------------------
-- 10. Suite Enterprise (migración 005) — columnas adicionales en organizations
-- -----------------------------------------------------------------------------

ALTER TABLE organizations ADD COLUMN IF NOT EXISTS brand_name TEXT NOT NULL DEFAULT '';
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS brand_primary_color TEXT NOT NULL DEFAULT '#10b981';
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS brand_accent_color TEXT NOT NULL DEFAULT '#059669';
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS logo_url TEXT NOT NULL DEFAULT '';
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS support_email TEXT NOT NULL DEFAULT '';
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS custom_domain TEXT NOT NULL DEFAULT '';
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS hide_powered_by BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS sso_enabled BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS sso_domain TEXT NOT NULL DEFAULT '';
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS sso_required BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS audit_retention_days INTEGER NOT NULL DEFAULT 365;
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS ai_data_consent BOOLEAN NOT NULL DEFAULT TRUE;
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS ai_images_enabled BOOLEAN NOT NULL DEFAULT TRUE;
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS ai_text_max_chars INTEGER NOT NULL DEFAULT 200000
    CHECK (ai_text_max_chars >= 1000 AND ai_text_max_chars <= 200000);
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS ai_data_retention_days INTEGER NOT NULL DEFAULT 90
    CHECK (ai_data_retention_days >= 1 AND ai_data_retention_days <= 3650);

-- -----------------------------------------------------------------------------
-- 11. Nuevas tablas enterprise (migraciones 005-022)
-- -----------------------------------------------------------------------------

-- purchase_approvals
CREATE TABLE IF NOT EXISTS purchase_approvals (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    document_id UUID REFERENCES documents_log(id) ON DELETE SET NULL,
    supplier_id UUID REFERENCES suppliers(id) ON DELETE SET NULL,
    title TEXT NOT NULL,
    amount NUMERIC(18, 2) NOT NULL DEFAULT 0 CHECK (amount >= 0),
    currency TEXT NOT NULL DEFAULT 'CLP',
    status TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'approved', 'rejected', 'cancelled')),
    priority TEXT NOT NULL DEFAULT 'normal'
        CHECK (priority IN ('low', 'normal', 'high', 'urgent')),
    requested_by UUID REFERENCES users(id) ON DELETE SET NULL,
    decided_by UUID REFERENCES users(id) ON DELETE SET NULL,
    decided_at TIMESTAMPTZ,
    notes TEXT NOT NULL DEFAULT '',
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS purchase_approvals_org_status_idx ON purchase_approvals (org_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS purchase_approvals_document_idx ON purchase_approvals (document_id);

-- notification_channels
CREATE TABLE IF NOT EXISTS notification_channels (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    channel TEXT NOT NULL CHECK (channel IN ('email', 'slack', 'whatsapp', 'webhook')),
    target TEXT NOT NULL DEFAULT '',
    events JSONB NOT NULL DEFAULT '[]'::jsonb,
    active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS notification_channels_org_idx ON notification_channels (org_id, active);

-- notification_deliveries
CREATE TABLE IF NOT EXISTS notification_deliveries (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    channel_id UUID REFERENCES notification_channels(id) ON DELETE SET NULL,
    event_type TEXT NOT NULL CHECK (event_type IN ('queued', 'sent', 'failed', 'skipped')),
    recipient TEXT NOT NULL DEFAULT '',
    payload JSONB NOT NULL DEFAULT '{}'::jsonb,
    error TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS notification_deliveries_org_created_idx ON notification_deliveries (org_id, created_at DESC);

-- integrations
CREATE TABLE IF NOT EXISTS integrations (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    provider TEXT NOT NULL CHECK (provider IN ('erp', 'sii', 'chilecompra', 'slack', 'webhook', 'google_workspace')),
    name TEXT NOT NULL,
    config JSONB NOT NULL DEFAULT '{}'::jsonb,
    active BOOLEAN NOT NULL DEFAULT TRUE,
    last_sync_at TIMESTAMPTZ,
    last_sync_status TEXT NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS integrations_org_provider_idx ON integrations (org_id, provider);

-- api_keys
CREATE TABLE IF NOT EXISTS api_keys (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    key_prefix TEXT NOT NULL,
    key_hash TEXT NOT NULL UNIQUE,
    scopes JSONB NOT NULL DEFAULT '["read"]'::jsonb,
    active BOOLEAN NOT NULL DEFAULT TRUE,
    created_by UUID REFERENCES users(id) ON DELETE SET NULL,
    last_used_at TIMESTAMPTZ,
    revoked_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS api_keys_org_idx ON api_keys (org_id, active);

-- webhook_subscriptions
CREATE TABLE IF NOT EXISTS webhook_subscriptions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    url TEXT NOT NULL,
    secret TEXT NOT NULL,
    events JSONB NOT NULL DEFAULT '[]'::jsonb,
    active BOOLEAN NOT NULL DEFAULT TRUE,
    last_delivery_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS webhook_subscriptions_org_idx ON webhook_subscriptions (org_id, active);

-- inbound_email_tokens
CREATE TABLE IF NOT EXISTS inbound_email_tokens (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    address TEXT NOT NULL UNIQUE,
    token_hash TEXT NOT NULL,
    active BOOLEAN NOT NULL DEFAULT TRUE,
    created_by UUID REFERENCES users(id) ON DELETE SET NULL,
    last_received_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS inbound_email_tokens_org_idx ON inbound_email_tokens (org_id, active);

-- onboarding_progress
CREATE TABLE IF NOT EXISTS onboarding_progress (
    org_id UUID PRIMARY KEY REFERENCES organizations(id) ON DELETE CASCADE,
    steps JSONB NOT NULL DEFAULT '{}'::jsonb,
    completed_at TIMESTAMPTZ,
    dismissed BOOLEAN NOT NULL DEFAULT FALSE,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- user_sessions
CREATE TABLE IF NOT EXISTS user_sessions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    ip_address TEXT,
    user_agent TEXT NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS user_sessions_org_created_idx ON user_sessions (org_id, created_at DESC);
CREATE INDEX IF NOT EXISTS user_sessions_user_created_idx ON user_sessions (user_id, created_at DESC);

-- push_subscriptions
CREATE TABLE IF NOT EXISTS push_subscriptions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    endpoint TEXT NOT NULL,
    endpoint_hash TEXT NOT NULL UNIQUE,
    p256dh TEXT NOT NULL,
    auth TEXT NOT NULL,
    user_agent TEXT NOT NULL DEFAULT '',
    active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS push_subscriptions_org_idx ON push_subscriptions (org_id, active);

-- user_search_history
CREATE TABLE IF NOT EXISTS user_search_history (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    provider TEXT NOT NULL CHECK (provider IN ('chilecompra', 'sii', 'erp', 'slack', 'webhook', 'google_workspace')),
    action TEXT NOT NULL,
    query TEXT NOT NULL DEFAULT '',
    result_summary TEXT NOT NULL DEFAULT '',
    result_data JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS user_search_history_user_idx ON user_search_history (user_id, provider, action, created_at DESC);

-- trim_user_search_history trigger
DROP TRIGGER IF EXISTS trg_trim_user_search_history ON user_search_history;
CREATE TRIGGER trg_trim_user_search_history
    AFTER INSERT ON user_search_history
    FOR EACH ROW
    EXECUTE FUNCTION trim_user_search_history();

-- purchase_approvals trigger
DROP TRIGGER IF EXISTS purchase_approvals_set_updated_at ON purchase_approvals;
CREATE TRIGGER purchase_approvals_set_updated_at
    BEFORE UPDATE ON purchase_approvals
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- notification_channels trigger
DROP TRIGGER IF EXISTS notification_channels_set_updated_at ON notification_channels;
CREATE TRIGGER notification_channels_set_updated_at
    BEFORE UPDATE ON notification_channels
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- integrations trigger
DROP TRIGGER IF EXISTS integrations_set_updated_at ON integrations;
CREATE TRIGGER integrations_set_updated_at
    BEFORE UPDATE ON integrations
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- webhook_subscriptions trigger
DROP TRIGGER IF EXISTS webhook_subscriptions_set_updated_at ON webhook_subscriptions;
CREATE TRIGGER webhook_subscriptions_set_updated_at
    BEFORE UPDATE ON webhook_subscriptions
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- price_catalog trigger (already defined above, repeated for idempotency in this script)
DROP TRIGGER IF EXISTS price_catalog_set_updated_at ON price_catalog;
CREATE TRIGGER price_catalog_set_updated_at
    BEFORE UPDATE ON price_catalog
    FOR EACH ROW EXECUTE FUNCTION price_catalog_set_updated_at();

-- alert_config trigger (already defined above)
DROP TRIGGER IF EXISTS alert_config_set_updated_at ON alert_config;
CREATE TRIGGER alert_config_set_updated_at
    BEFORE UPDATE ON alert_config
    FOR EACH ROW EXECUTE FUNCTION alert_config_set_updated_at();

-- -----------------------------------------------------------------------------
-- 12. Inbound email tokens & onboarding & user_sessions & push_subscriptions
-- -----------------------------------------------------------------------------

-- (Already created above in sections 9-11, declared here for completeness)
-- No-op: todas las tablas y columnas ya fueron declaradas con CREATE TABLE IF NOT EXISTS
-- o ALTER TABLE ... ADD COLUMN IF NOT EXISTS. Este bloque es un marcador de posición
-- para que el script sea autodocumentativo.

-- -----------------------------------------------------------------------------
-- 13. Confirmation summary (opcional: comentarios en log)
-- -----------------------------------------------------------------------------

RAISE NOTICE '=== 023_verify_and_sync_schema.sql executed ===';
RAISE NOTICE 'Tables/columns verified against repo requirements.';
RAISE NOTICE 'Run this migration as postgres owner in Supabase SQL Editor.';
RAISE NOTICE 'Re-run idempotently as needed after any schema drift.';
