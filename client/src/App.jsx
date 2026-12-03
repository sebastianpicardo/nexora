import { useEffect, useRef, useState } from "react";
import { useAuth } from "./context/AuthContext";
import { api } from "./lib/api";
import HelpChat from "./components/HelpChat";
import Layout from "./components/Layout";
import UploadModal from "./components/UploadModal";
import LandingPage from "./pages/LandingPage";
import LoginPage from "./pages/LoginPage";
import DashboardPage from "./pages/DashboardPage";
import TeamPage from "./pages/TeamPage";
import ProfilePage from "./pages/ProfilePage";
import SuperAdminPage from "./pages/SuperAdminPage";
import SettingsPage from "./pages/SettingsPage";
import EnterprisePage from "./pages/EnterprisePage";
import NativeIntegrationsPage from "./pages/NativeIntegrationsPage";
import PricingPage from "./pages/PricingPage";
import PurchasesInboxPage from "./pages/PurchasesInboxPage";
import ApprovalsHubPage from "./pages/ApprovalsHubPage";
import IntelligencePage from "./pages/IntelligencePage";
import DirectoryPage from "./pages/DirectoryPage";
import AuditExpressPage from "./pages/AuditExpressPage";
import AutomationPage from "./pages/AutomationPage";

const DEFAULT_TABS = {
  purchases: "documents",
  "approvals-hub": "smart",
  intelligence: "overview",
  directory: "suppliers",
};

const LEGACY_VIEWS = {
  documents: ["purchases", "documents"],
  items: ["purchases", "items"],
  exceptions: ["purchases", "exceptions"],
  approvals: ["approvals-hub", "manual"],
  "auto-approvals": ["approvals-hub", "smart"],
  analytics: ["intelligence", "overview"],
  opportunities: ["intelligence", "opportunities"],
  forecast: ["intelligence", "forecast"],
  suppliers: ["directory", "suppliers"],
  "price-catalog": ["directory", "catalog"],
  "margin-guardian": ["intelligence", "margin"],
  "optimal-purchase": ["intelligence", "compare"],
  "compra-agil": ["intelligence", "compra-agil"],
};

const HELP_TOPICS = {
  purchases: { documents: "documents", items: "items", exceptions: "exceptions" },
  "approvals-hub": { smart: "auto-approvals", manual: "approvals" },
  intelligence: {
    overview: "analytics",
    opportunities: "opportunities",
    margin: "margin",
    compare: "compare",
    "compra-agil": "compra-agil",
    forecast: "forecast",
  },
  directory: { suppliers: "suppliers", catalog: "price-catalog" },
};

function getInitialAuthMode() {
  if (typeof window === "undefined") return null;
  const params = new URLSearchParams(window.location.search);
  if (params.get("reset_token")) return "reset";
  if (params.get("verify_token")) return "verify";
  if (params.get("invite")) return "login";
  const auth = params.get("auth");
  if (auth === "register") return "register";
  if (auth === "login" || auth === "error" || auth === "ok") return "login";
  return null;
}

function Splash() {
  return (
    <div className="splash">
      <div className="brand-mark large">N</div>
      <div>
        <div className="splash-title">NEXORA</div>
        <div className="splash-sub">Cargando tu espacio de trabajo…</div>
      </div>
    </div>
  );
}

export default function App() {
  const { user, loading, error, canManage, isSuperAdmin, refresh, refreshBilling } = useAuth();
  const [view, setView] = useState("dashboard");
  const [tabs, setTabs] = useState(DEFAULT_TABS);
  const [uploadOpen, setUploadOpen] = useState(false);
  const [uploadOptions, setUploadOptions] = useState(null);
  const [dataVersion, setDataVersion] = useState(0);
  const [authMode, setAuthMode] = useState(getInitialAuthMode);
  const hadUser = useRef(false);

  useEffect(() => {
    if (user) {
      hadUser.current = true;
    } else if (hadUser.current) {
      setAuthMode(null);
    }
  }, [user]);

  useEffect(() => {
    if (!user) return;
    const params = new URLSearchParams(window.location.search);
    const token = params.get("invite");
    if (!token) return;
    api("/api/team/invitations/accept", {
      method: "POST",
      body: JSON.stringify({ token }),
    })
      .catch(() => null)
      .finally(() => {
        params.delete("invite");
        const query = params.toString();
        window.history.replaceState({}, "", `${window.location.pathname}${query ? `?${query}` : ""}`);
        refresh();
      });
  }, [user, refresh]);

  useEffect(() => {
    if (["admin", "backups"].includes(view) && !isSuperAdmin) setView("dashboard");
    if (["team", "billing", "settings", "enterprise", "integrations"].includes(view) && !canManage) {
      setView("dashboard");
    }
  }, [view, isSuperAdmin, canManage]);

  function navigate(next) {
    const legacy = LEGACY_VIEWS[next];
    if (legacy) {
      const [group, tab] = legacy;
      setView(group);
      setTabs((current) => ({ ...current, [group]: tab }));
      return;
    }
    setView(next);
  }

  function changeTab(group, tab) {
    setTabs((current) => ({ ...current, [group]: tab }));
  }

  function openUpload(options = null) {
    setUploadOptions(options);
    setUploadOpen(true);
  }

  function closeUpload() {
    setUploadOpen(false);
    setUploadOptions(null);
  }

  function handleUploaded() {
    setDataVersion((version) => version + 1);
    refreshBilling?.();
  }

  const helpView = HELP_TOPICS[view]?.[tabs[view]] || view;

  if (loading) return <Splash />;
  if (!user) {
    if (authMode) {
      return (
        <LoginPage
          error={error}
          initialMode={authMode}
          onBack={() => setAuthMode(null)}
        />
      );
    }
    return (
      <LandingPage
        onLogin={() => setAuthMode("login")}
        onRegister={() => setAuthMode("register")}
      />
    );
  }

  function renderView() {
    if (view === "dashboard") {
      return (
        <DashboardPage
          onNavigate={navigate}
          onUpload={openUpload}
          onDataChanged={handleUploaded}
        />
      );
    }
    if (view === "purchases") {
      return (
        <PurchasesInboxPage
          tab={tabs.purchases}
          onTabChange={(tab) => changeTab("purchases", tab)}
          onUpload={openUpload}
        />
      );
    }
    if (view === "approvals-hub") {
      return (
        <ApprovalsHubPage
          tab={tabs["approvals-hub"]}
          onTabChange={(tab) => changeTab("approvals-hub", tab)}
          onUpload={openUpload}
        />
      );
    }
    if (view === "intelligence") {
      return (
        <IntelligencePage
          tab={tabs.intelligence}
          onTabChange={(tab) => changeTab("intelligence", tab)}
          onNavigate={navigate}
          onUpload={openUpload}
        />
      );
    }
    if (view === "directory") {
      return (
        <DirectoryPage
          tab={tabs.directory}
          onTabChange={(tab) => changeTab("directory", tab)}
          onUpload={openUpload}
        />
      );
    }
    if (view === "automation") return <AutomationPage onNavigate={navigate} />;
    if (view === "audit-express") return <AuditExpressPage onNavigate={navigate} onUpload={openUpload} />;
    if (view === "enterprise") return <EnterprisePage onNavigate={navigate} />;
    if (view === "integrations") return <NativeIntegrationsPage onNavigate={navigate} />;
    if (view === "team") return <TeamPage onNavigate={navigate} />;
    if (view === "billing") return <PricingPage />;
    if (view === "settings") return <SettingsPage />;
    if (view === "profile") return <ProfilePage />;
    if (view === "admin") return <SuperAdminPage />;
    return <DashboardPage onNavigate={navigate} onUpload={openUpload} />;
  }

  return (
    <>
      <Layout
        active={view}
        onNavigate={navigate}
        helpView={helpView}
        dataVersion={dataVersion}
      >
        <div className="view-slot" key={`${view}-${dataVersion}`}>
          {renderView()}
        </div>
        <HelpChat />
      </Layout>
      {uploadOpen ? (
        <UploadModal
          initialMode={uploadOptions?.mode}
          initialDocType={uploadOptions?.docType}
          onClose={closeUpload}
          onUploaded={handleUploaded}
          onNavigate={navigate}
        />
      ) : null}
    </>
  );
}
