import { useEffect } from "react";
import { formatMoney } from "../lib/format";
import {
  ArrowRightIcon,
  CheckIcon,
  SparkIcon,
  TrendUpIcon,
  UploadIcon,
  XIcon,
} from "./Icons";

export default function SavingsQuickModal({
  summary,
  currency = "CLP",
  exceptionsPending = 0,
  folioGaps = 0,
  onClose,
  onNavigate,
  onUpload,
}) {
  const detected = Number(summary?.potential_savings ?? summary?.total_savings ?? 0);
  const verified = Number(summary?.verified_savings ?? summary?.total_savings ?? 0);
  const pending = Number(
    summary?.pending_savings ?? Math.max(detected - verified, 0),
  );
  const noSavings = detected <= 0 && verified <= 0 && pending <= 0;

  useEffect(() => {
    function handleKey(event) {
      if (event.key === "Escape") onClose?.();
    }
    document.addEventListener("keydown", handleKey);
    document.body.classList.add("modal-open");
    return () => {
      document.removeEventListener("keydown", handleKey);
      document.body.classList.remove("modal-open");
    };
  }, [onClose]);

  function go(target) {
    onClose?.();
    onNavigate?.(target);
  }

  function upload() {
    onClose?.();
    onUpload?.({ mode: "document" });
  }

  return (
    <div
      className="modal-overlay"
      role="dialog"
      aria-modal="true"
      aria-label="Resumen rápido de ahorros"
      onMouseDown={() => onClose?.()}
    >
      <div className="modal savings-quick-modal" onMouseDown={(event) => event.stopPropagation()}>
        <div className="modal-head">
          <div className="upload-modal-heading">
            <span className="upload-modal-icon"><SparkIcon /></span>
            <div>
              <div className="topbar-eyebrow">Resumen rápido</div>
              <h2>Tus ahorros detectados</h2>
            </div>
          </div>
          <button type="button" className="icon-button" onClick={onClose} aria-label="Cerrar">
            <XIcon />
          </button>
        </div>

        <div className="modal-body savings-quick-body">
          <p className="savings-quick-intro">
            {noSavings
              ? "Todavía no hay ahorros detectados. Sube una segunda cotización o importa tu RCV para comparar precios y encontrar oportunidades."
              : "Esto es lo que NEXORA encontró en tus documentos. Puedes revisar el detalle completo en Ahorros o Auditoría Express."}
          </p>

          <div className="savings-quick-grid">
            <div className="savings-quick-metric primary">
              <span><SparkIcon /> Ahorro detectado</span>
              <strong>{formatMoney(detected, currency)}</strong>
            </div>
            <div className="savings-quick-metric ok">
              <span><CheckIcon /> Verificado</span>
              <strong>{formatMoney(verified, currency)}</strong>
            </div>
            <div className="savings-quick-metric warning">
              <span><TrendUpIcon /> Por recuperar</span>
              <strong>{formatMoney(pending, currency)}</strong>
            </div>
          </div>

          <div className="savings-quick-findings">
            <div>
              <strong>{exceptionsPending}</strong>
              <span>Excepciones pendientes</span>
            </div>
            <div>
              <strong>{folioGaps}</strong>
              <span>Brechas de folios RCV</span>
            </div>
          </div>

          <div className="savings-quick-actions">
            {exceptionsPending > 0 ? (
              <button type="button" className="button primary" onClick={() => go("exceptions")}>
                <CheckIcon /> Revisar alertas
              </button>
            ) : noSavings && onUpload ? (
              <button type="button" className="button primary" onClick={upload}>
                <UploadIcon /> Subir documento
              </button>
            ) : (
              <button type="button" className="button primary" onClick={() => go("intelligence")}>
                <TrendUpIcon /> Ver ahorros <ArrowRightIcon />
              </button>
            )}
            <button type="button" className="button ghost" onClick={() => go("audit-express")}>
              <SparkIcon /> Auditoría Express
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}
