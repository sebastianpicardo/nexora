#!/usr/bin/env python3
"""scripts/check_schema.py

Diagnóstico de esquema: comprueba si la BD conectada tiene todas las tablas,
columnas e índices que los repositorios de NEXORA esperan.

Uso (dev):
    python scripts/check_schema.py

Uso (producción, con .env):
    . .env && python scripts/check_schema.py

Si faltan tablas o columnas, el script las reporta y sugiere ejecutar
database/migrations/023_verify_and_sync_schema.sql como dueño (postgres).
"""

from __future__ import annotations

import os
import sys

from dotenv import load_dotenv

# Cargar .env (solo en desarrollo; en producción las vars ya vienen de Render)
load_dotenv()

DATABASE_URL = os.getenv(
    "DATABASE_URL"
    or "postgresql://postgres:postgres@localhost:5432/postgres"
)


def get_missing_tables_and_cols() -> dict[str, list[str]]:
    """Return dict {table_name: [missing_column_names]} for expected columns.

    Se basa en un mapeo esperado por los repositorios de NEXORA.
    """
    expected: dict[str, list[str]] = {
        "organizations": [
            "id",
            "name",
            "plan_id",
            "brand_name",
            "brand_primary_color",
            "brand_accent_color",
            "logo_url",
            "support_email",
            "custom_domain",
            "hide_powered_by",
            "sso_enabled",
            "sso_domain",
            "sso_required",
            "audit_retention_days",
            "ai_data_consent",
            "ai_images_enabled",
            "ai_text_max_chars",
            "ai_data_retention_days",
            "price_spike_threshold_pct",
            "min_confidence",
            "default_currency",
        ],
        "users": [
            "id",
            "org_id",
            "email",
            "google_id",
            "password_hash",
            "name",
            "avatar_url",
            "role",
            "active",
            "email_verified",
            "last_login_at",
            "job_title",
            "phone",
            "timezone",
            "notify_quota",
            "notify_weekly",
        ],
        "suppliers": ["id", "org_id", "name", "normalized_name", "tax_id", "email",
                      "created_at", "updated_at"],
        "documents_log": [
            "id",
            "org_id",
            "supplier_id",
            "uploaded_by",
            "original_filename",
            "storage_path",
            "file_hash",
            "mime_type",
            "file_size_bytes",
            "doc_type",
            "status",
            "extraction_provider",
            "extraction_model",
            "raw_text",
            "error_message",
            "metadata",
            "created_at",
            "updated_at",
            "processing_started_at",
            "processed_at",
        ],
        "items_history": [
            "id",
            "org_id",
            "document_id",
            "supplier_id",
            "sku",
            "original_description",
            "normalized_description",
            "original_unit",
            "base_unit",
            "unit_factor",
            "quantity",
            "package_size",
            "original_unit_price",
            "normalized_unit_price",
            "currency",
            "price_date",
            "confidence",
            "review_status",
            "source_page",
            "source_text",
            "metadata",
            "created_at",
            "updated_at",
        ],
        "exceptions_log": [
            "id",
            "org_id",
            "document_id",
            "item_id",
            "type",
            "severity",
            "reason",
            "evidence",
            "status",
            "resolution",
            "notes",
            "resolved_by",
            "resolved_at",
            "created_at",
            "updated_at",
        ],
        "price_catalog": [
            "id",
            "org_id",
            "sku",
            "name",
            "description",
            "unit",
            "cost_price",
            "sale_price",
            "margin_pct",
            "category",
            "supplier_name",
            "active",
            "created_at",
            "updated_at",
        ],
        "alert_config": [
            "id",
            "org_id",
            "alert_type",
            "threshold_pct",
            "enabled",
            "channels",
            "email_recipients",
            "slack_channels",
            "last_triggered_at",
            "created_at",
            "updated_at",
        ],
        "ai_usage": [
            "id",
            "org_id",
            "user_id",
            "document_id",
            "kind",
            "provider",
            "model",
            "input_tokens",
            "output_tokens",
            "estimated_cost_usd",
            "status",
            "metadata",
            "created_at",
        ],
        "canonical_products": [
            "id",
            "org_id",
            "name",
            "normalized_name",
            "base_unit",
            "brand",
            "presentation",
            "created_at",
            "updated_at",
        ],
        "product_aliases": [
            "id",
            "org_id",
            "canonical_product_id",
            "supplier_id",
            "sku",
            "alias_name",
            "normalized_alias",
            "confirmed",
            "created_at",
            "updated_at",
        ],
        "savings_tracking": [
            "id",
            "org_id",
            "opportunity_key",
            "status",
            "realized_amount",
            "currency",
            "notes",
            "title",
            "sku",
            "product",
            "supplier_before",
            "supplier_after",
            "document_before_id",
            "document_after_id",
            "unit_price_before",
            "unit_price_after",
            "quantity",
            "evidence",
            "realized_at",
            "created_at",
            "updated_at",
        ],
        "rcv_documents": [
            "id",
            "org_id",
            "period",
            "tipo_doc",
            "folio",
            "rut_emisor",
            "supplier_name",
            "net_amount",
            "tax_amount",
            "total_amount",
            "currency",
            "source_file",
            "metadata",
            "created_at",
            "updated_at",
        ],
        "compra_agil_opportunities": [
            "id",
            "org_id",
            "external_id",
            "title",
            "buyer",
            "region",
            "closes_at",
            "budget_clp",
            "status",
            "source",
            "items",
            "metadata",
            "created_at",
            "updated_at",
        ],
        "automation_runs": [
            "id",
            "org_id",
            "document_id",
            "status",
            "trigger_source",
            "filename",
            "requested_by",
            "stages",
            "summary",
            "results",
            "ai_used",
            "error_message",
            "created_at",
            "updated_at",
            "completed_at",
        ],
        "user_search_history": [
            "id",
            "user_id",
            "provider",
            "action",
            "query",
            "result_summary",
            "result_data",
            "created_at",
        ],
        "push_subscriptions": [
            "id",
            "org_id",
            "user_id",
            "endpoint",
            "endpoint_hash",
            "p256dh",
            "auth",
            "user_agent",
            "active",
            "created_at",
        ],
        "invoices": [
            "id",
            "org_id",
            "provider",
            "provider_invoice_id",
            "amount",
            "currency",
            "status",
            "period_start",
            "period_end",
            "paid_at",
            "metadata",
            "created_at",
            "updated_at",
        ],
        "auth_tokens": [
            "id",
            "user_id",
            "token_type",
            "token_hash",
            "expires_at",
            "consumed_at",
            "created_at",
        ],
        "audit_events": [
            "id",
            "org_id",
            "user_id",
            "action",
            "entity_type",
            "entity_id",
            "metadata",
            "ip_address",
            "created_at",
        ],
        "team_invitations": [
            "id",
            "org_id",
            "email",
            "role",
            "status",
            "token",
            "invited_by",
            "expires_at",
            "accepted_at",
            "created_at",
            "updated_at",
        ],
        "onboarding_progress": [
            "org_id",
            "steps",
            "completed_at",
            "dismissed",
            "updated_at",
        ],
        "user_sessions": [
            "id",
            "org_id",
            "user_id",
            "ip_address",
            "user_agent",
            "created_at",
        ],
        "api_keys": [
            "id",
            "org_id",
            "name",
            "key_prefix",
            "key_hash",
            "scopes",
            "active",
            "created_by",
            "last_used_at",
            "revoked_at",
            "created_at",
        ],
        "webhook_subscriptions": [
            "id",
            "org_id",
            "url",
            "secret",
            "events",
            "active",
            "last_delivery_at",
            "created_at",
            "updated_at",
        ],
        "inbound_email_tokens": [
            "id",
            "org_id",
            "address",
            "token_hash",
            "active",
            "created_by",
            "last_received_at",
            "created_at",
        ],
    }

    import psycopg
    from psycopg.rows import dict_row

    missing: dict[str, list[str]] = {}
    try:
        conn = psycopg.connect(DATABASE_URL)
        conn.autocommit = True
        cur = conn.cursor(row_factory=dict_row)

        # Obtener todas las columnas reales de la BD
        cur.execute(
            "SELECT table_name, column_name FROM information_schema.columns "
            "WHERE table_schema = 'public' ORDER BY table_name, ordinal_position"
        )
        real_cols: dict[str, set[str]] = {}
        for row in cur.fetchall():
            t = row["table_name"]
            real_cols.setdefault(t, set()).add(row["column_name"])

        cur.close()
        conn.close()

        # Verificar cada tabla esperada
        for table, expected_cols in expected.items():
            real = real_cols.get(table, set())
            missing_cols = [c for c in expected_cols if c not in real]
            if missing_cols:
                missing[table] = missing_cols

    except Exception as e:
        print(f"❌ Error conectando a la BD: {e}", file=sys.stderr)
        sys.exit(1)

    return missing


def main() -> None:
    missing = get_missing_tables_and_cols()

    if not missing:
        print("✅ Todas las tablas y columnas críticas están presentes en la BD.")
        return

    print("⚠️  Faltando tablas/columnas en la BD frente al modelo de repositorios:\n")
    for table, cols in sorted(missing.items()):
        print(f"  Tabla: {table}")
        for c in cols:
            print(f"    - FALTA: {c}")

    print("\n💡 Sugerencia: Ejecute el script de sincronización idempotente:")
    print("    psql -U postgres -d nexora -f database/migrations/023_verify_and_sync_schema.sql")
    print("  (como dueño 'postgres' en el SQL Editor de Supabase).")


if __name__ == "__main__":
    main()
