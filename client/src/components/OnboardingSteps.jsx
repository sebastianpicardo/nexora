import { useState } from "react";
import { useAuth } from "../context/AuthContext";
import { api } from "../lib/api";
import { ArrowRightIcon, CheckIcon, SparkIcon, UploadIcon } from "./Icons";

export default function OnboardingSteps({
  documentsTotal = 0,
  rcvTotal = 0,
  itemsTotal = 0,
  savings = 0,
  onUpload,
  onNavigate,
  onShowSavings,
  onRefresh,
  canOperate = true,
}) {
  const { canManage } = useAuth();
  const [demoBusy, setDemoBusy] = useState(false);
  const [demoError, setDemoError] = useState("");

  const step1Done = documentsTotal >= 1;
  const step2Done = documentsTotal >= 2 || rcvTotal >= 1;
  const step3Done = Number(savings) > 0;
  const completed = [step1Done, step2Done, step3Done].filter(Boolean).length;

  async function loadDemo() {
    setDemoBusy(true);
    setDemoError("");
    try {
      await api("/api/enterprise/onboarding/demo?months=3", { method: "POST" });
      onRefresh?.();
    } catch (err) {
      setDemoError(err.message || "No se pudo cargar el ejemplo de ferretería.");
    } finally {
      setDemoBusy(false);
    }
  }

  function handleStep(step) {
    if (step.done) return;
    if (step.id === 1) {
      onUpload?.({ mode: "document" });
      return;
    }
    if (step.id === 2) {
      onUpload?.({ mode: "document" });
      return;
    }
    onShowSavings?.();
  }

  const steps = [
    {
      id: 1,
      title: "Sube tu primera cotización o factura",
      detail: "Con detalle de productos para leer precios.",
      done: step1Done,
    },
    {
      id: 2,
      title: "Sube una segunda cotización o tu RCV",
      detail: "Para comparar precios entre proveedores o conciliar folios.",
      done: step2Done,
    },
    {
      id: 3,
      title: "Revisa los ahorros detectados",
      detail: "Verás cuánto puedes recuperar en CLP.",
      done: step3Done,
    },
  ];

  const activeStepId = steps.find((step) => !step.done)?.id ?? null;

  let card;
  if (!step1Done) {
    card = {
      tone: "info",
      title: "Empecemos con tu primer documento",
      body: "Sube una cotización, factura o lista de precios. También puedes explorar NEXORA con un ejemplo de ferretería en menos de un minuto.",
      actions: (
        <>
          {canOperate ? (
            <button type="button" className="button primary" onClick={onUpload}>
              <UploadIcon /> Subir documento
            </button>
          ) : null}
          {canManage ? (
            <button
              type="button"
              className="button ghost"
              onClick={loadDemo}
              disabled={demoBusy}
            >
              <SparkIcon /> {demoBusy ? "Cargando ejemplo…" : "Cargar ejemplo de ferretería"}
            </button>
          ) : null}
        </>
      ),
    };
  } else if (!step2Done) {
    card = {
      tone: "success",
      title: `¡Listo! Ya cargaste tu primer documento${itemsTotal ? ` con ${itemsTotal} ítems` : ""}.`,
      body: "Sube una segunda cotización o factura del mismo producto, o importa tu RCV del SII, para que NEXORA compare precios y calcule cuánto puedes ahorrar.",
      actions: (
        <>
          {canOperate ? (
            <button type="button" className="button primary" onClick={onUpload}>
              <UploadIcon /> Subir segundo documento
            </button>
          ) : null}
          <button
            type="button"
            className="button ghost"
            onClick={() => onNavigate?.("audit-express")}
          >
            <SparkIcon /> Importar RCV
          </button>
        </>
      ),
    };
  } else if (!step3Done) {
    card = {
      tone: "info",
      title: "Ya tienes con qué comparar",
      body: "Estamos comparando tus documentos. Cuando el mismo producto aparezca en dos proveedores, verás aquí cuánto puedes ahorrar.",
      actions: (
        <button
          type="button"
          className="button ghost"
          onClick={() => onNavigate?.("audit-express")}
        >
          <SparkIcon /> Ver Auditoría Express
        </button>
      ),
    };
  } else {
    card = {
      tone: "success",
      title: "¡Tus primeros pasos están completos!",
      body: "NEXORA ya detectó ahorros potenciales. Revisa las oportunidades y negocia con tus proveedores.",
      actions: (
        <button
          type="button"
          className="button primary"
          onClick={() => onNavigate?.("audit-express")}
        >
          <SparkIcon /> Ver mis ahorros
        </button>
      ),
    };
  }

  return (
    <section className="card onboarding-steps">
      <div className="onboarding-head">
        <div>
          <span className="onboarding-kicker">Tus primeros pasos</span>
          <h2>Pon NEXORA a trabajar en 3 pasos</h2>
        </div>
        <span className="onboarding-progress">{completed} de 3 completados</span>
      </div>

      <ol className="onboarding-list">
        {steps.map((step) => {
          const locked = step.done || (step.id !== 3 && !canOperate);
          return (
            <li key={step.id}>
              <button
                type="button"
                className={`onboarding-step ${step.done ? "done" : ""} ${
                  step.id === activeStepId ? "active" : ""
                }`}
                onClick={() => handleStep(step)}
                disabled={locked}
                aria-label={`${step.title}${step.done ? " (completado)" : ""}`}
              >
                <span className="onboarding-check">{step.done ? <CheckIcon /> : step.id}</span>
                <span className="onboarding-step-copy">
                  <span className="onboarding-step-title">
                    <strong>{step.title}</strong>
                    {step.id === activeStepId ? (
                      <span className="onboarding-now">Ahora</span>
                    ) : null}
                  </span>
                  <small>{step.detail}</small>
                </span>
                {!step.done ? (
                  <span className="onboarding-step-action">
                    Hacer ahora <ArrowRightIcon />
                  </span>
                ) : null}
              </button>
            </li>
          );
        })}
      </ol>

      <div className={`onboarding-card ${card.tone}`}>
        <div>
          <strong>{card.title}</strong>
          <p>{card.body}</p>
          {demoError ? <p className="muted small">{demoError}</p> : null}
        </div>
        <div className="onboarding-actions">{card.actions}</div>
      </div>
    </section>
  );
}
