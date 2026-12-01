import { test, expect, type Page, type Route } from "@playwright/test";

type AppState = {
  used: number;
  limit: number;
  documentsTotal: number;
  itemsTotal: number;
  rcvTotal: number;
  savings: number;
};

const USER = {
  id: "00000000-0000-0000-0000-000000000001",
  name: "Ana Dueña",
  email: "ana@ferreteria.cl",
  role: "owner",
};

const ORGANIZATION = {
  id: "00000000-0000-0000-0000-000000000002",
  name: "Ferretería Los Andes",
  default_currency: "CLP",
  price_spike_threshold_pct: 10,
};

function json(route: Route, body: unknown, status = 200) {
  return route.fulfill({ status, contentType: "application/json", body: JSON.stringify(body) });
}

function summary(state: AppState) {
  return {
    documents_total: state.documentsTotal,
    documents_processed: state.documentsTotal,
    documents_pending: 0,
    rcv_documents_total: state.rcvTotal,
    items_total: state.itemsTotal,
    exceptions_pending: 0,
    price_alerts_pending: 0,
    spend_by_currency: [],
    monthly_purchases: [],
    quota: {
      used: state.used,
      limit: state.limit,
      remaining: Math.max(state.limit - state.used, 0),
      percentage: Math.round((state.used / state.limit) * 100),
      unlimited: false,
      period_start: "2026-01-01",
      period_end: "2026-02-01",
    },
    recent_documents: [],
    pending_exceptions: [],
    total_savings: state.savings,
    potential_savings: state.savings,
    verified_savings: state.savings,
    pending_savings: 0,
    savings_currency: "CLP",
    suppliers_count: 0,
    scorecards_count: 0,
    approvals_pending: 0,
    approvals_amount: 0,
  };
}

function billing(state: AppState) {
  return {
    subscription: {
      plan_id: "free",
      plan_name: "Free",
      status: "active",
      current_period_start: "2026-01-01",
      current_period_end: "2026-02-01",
    },
    usage: summary(state).quota,
    plans: [],
  };
}

const DOCUMENT = {
  id: "00000000-0000-0000-0000-000000000003",
  org_id: ORGANIZATION.id,
  supplier_id: null,
  supplier_name: null,
  uploaded_by: USER.id,
  uploaded_by_name: USER.name,
  original_filename: "cotizacion.pdf",
  mime_type: "application/pdf",
  file_size_bytes: 1024,
  doc_type: "quote",
  status: "queued",
  extraction_provider: null,
  extraction_model: null,
  error_message: null,
  metadata: {},
  created_at: "2026-01-10T12:00:00Z",
  updated_at: "2026-01-10T12:00:00Z",
  processing_started_at: null,
  processed_at: null,
};

async function mockApp(page: Page, state: AppState) {
  await page.route("**/api/**", async (route) => {
    const request = route.request();
    const path = new URL(request.url()).pathname;
    const method = request.method();

    if (path === "/api/auth/me") {
      return json(route, { user: USER, organization: ORGANIZATION });
    }
    if (path === "/api/enterprise/branding") {
      return json(route, {
        brand_name: "",
        brand_primary_color: "#10b981",
        brand_accent_color: "#059669",
        logo_url: "",
        support_email: "",
        custom_domain: "",
        hide_powered_by: false,
      });
    }
    if (path === "/api/billing/summary") return json(route, billing(state));
    if (path === "/api/dashboard/summary") return json(route, summary(state));
    if (path === "/api/suppliers") return json(route, { items: [] });
    if (path === "/api/enterprise/onboarding") return json(route, { demo_seeded: false });
    if (path === "/api/leaks/audit") {
      return json(route, {
        findings: [],
        summary: {},
        action_plan: [],
        coverage: {},
        assumptions: [],
        currency: "CLP",
        window_days: 90,
      });
    }
    if (path === "/api/leaks/comparator") return json(route, { items: [], currency: "CLP" });
    if (path === "/api/leaks/negotiation") {
      return json(route, { suppliers: [], total_estimated_savings: 0, currency: "CLP" });
    }
    if (path === "/api/leaks/weekly-report") {
      return json(route, { summary: {}, highlights: [], top_findings: [], currency: "CLP" });
    }
    if (path === "/api/leaks/rcv/completeness") {
      return json(route, {
        period: "2026-01",
        available_periods: [],
        currency: "CLP",
        total_documents: 0,
        with_detail: 0,
        missing: 0,
        completeness_pct: 0,
        missing_amount: 0,
        message: "Sin documentos RCV cargados.",
        missing_documents: [],
      });
    }
    if (path === "/api/leaks/rcv" && method === "POST") {
      state.rcvTotal += 4;
      return json(route, {
        rcv_type: "document",
        currency: "CLP",
        folios_count: 4,
        rows: [
          { line: 1, folio: "1001", tipo_doc: "33", total: 119000 },
          { line: 2, folio: "1002", tipo_doc: "33", total: 59500 },
          { line: 3, folio: "1004", tipo_doc: "33", total: 23800 },
          { line: 4, folio: "1005", tipo_doc: "33", total: 35700 },
        ],
        counts: { nuevos: 0, actualizados: 0, sin_cambio: 0, discrepancias: 0 },
        folio_gaps: {
          count: 1,
          missing_folios: 1,
          ranges: [{ tipo_doc: "33", from: 1003, to: 1003, missing: 1 }],
        },
      });
    }
    if (path === "/api/documents/ingest" && method === "POST") {
      state.used += 1;
      state.documentsTotal += 1;
      state.itemsTotal += 3;
      return json(route, {
        success: true,
        duplicate: false,
        document: DOCUMENT,
        message: "Documento recibido.",
      });
    }
    if (path === "/api/compra-agil/opportunities") return json(route, { opportunities: [] });

    return json(route, {});
  });
}

test("el inicio guiado muestra el progreso real y la cuota del plan en el sidebar", async ({ page }) => {
  const state: AppState = {
    used: 1,
    limit: 25,
    documentsTotal: 1,
    itemsTotal: 5,
    rcvTotal: 0,
    savings: 0,
  };
  await mockApp(page, state);

  await page.goto("/");

  const onboarding = page.locator(".onboarding-steps");
  await expect(onboarding).toBeVisible();
  await expect(onboarding.getByText("Pon NEXORA a trabajar en 3 pasos")).toBeVisible();
  await expect(onboarding.getByText("1 de 3 completados")).toBeVisible();
  await expect(
    onboarding.getByText(/Ya cargaste tu primer documento con 5 ítems/),
  ).toBeVisible();

  const sidebar = page.locator(".sidebar");
  await expect(sidebar.getByText("1 / 25 documentos")).toBeVisible();
});

test("Importar RCV abre el selector y muestra folios y brechas", async ({ page }) => {
  const state: AppState = {
    used: 0,
    limit: 25,
    documentsTotal: 0,
    itemsTotal: 0,
    rcvTotal: 0,
    savings: 0,
  };
  await mockApp(page, state);

  await page.goto("/");
  await page.locator(".sidebar").getByRole("button", { name: /Auditoría Express/ }).click();
  await expect(page.locator(".audit-page")).toBeVisible();

  const hero = page.locator(".audit-hero-actions");
  const [fileChooser] = await Promise.all([
    page.waitForEvent("filechooser"),
    hero.getByRole("button", { name: /^Importar RCV$/ }).click(),
  ]);
  await fileChooser.setFiles({
    name: "rcv_compras.csv",
    mimeType: "text/csv",
    buffer: Buffer.from("Tipo DTE;Folio;Total\n33;1001;119000\n"),
  });

  const result = page.locator(".audit-rcv-result");
  await expect(result).toBeVisible();
  await expect(result.getByText(/Importado: 4 folios/)).toBeVisible();
  await expect(result.getByText(/1 folio\(s\) faltante/)).toBeVisible();
});

test("la cuota del sidebar se actualiza tras subir un documento", async ({ page }) => {
  const state: AppState = {
    used: 0,
    limit: 25,
    documentsTotal: 0,
    itemsTotal: 0,
    rcvTotal: 0,
    savings: 0,
  };
  await mockApp(page, state);

  await page.goto("/");

  const sidebar = page.locator(".sidebar");
  await expect(sidebar.getByText("0 / 25 documentos")).toBeVisible();

  await page.locator(".banner-primary").click();
  await expect(page.locator(".upload-modal")).toBeVisible();

  await page.locator('.upload-modal input[type="file"]').setInputFiles({
    name: "cotizacion.pdf",
    mimeType: "application/pdf",
    buffer: Buffer.from("%PDF-1.4 mock"),
  });
  await page.getByRole("button", { name: "Procesar documento" }).click();

  await expect(sidebar.getByText("1 / 25 documentos")).toBeVisible({ timeout: 15000 });
});
