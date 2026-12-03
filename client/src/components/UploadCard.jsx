import { useEffect, useRef, useState } from "react";
import { motion, AnimatePresence } from "framer-motion";
import { api } from "../lib/api";
import { UploadIcon, CheckIcon, SparkIcon } from "./Icons";
import Toast from "./Toast";

const DOC_TYPES = [
  { value: "quote", label: "Cotización" },
  { value: "invoice", label: "Factura" },
  { value: "price_list", label: "Lista de precios" },
];

const AI_STEPS = [
  { key: "upload", label: "Subiendo archivo...", icon: "📤" },
  { key: "extract", label: "Extrayendo ítems y precios...", icon: "📄" },
  { key: "verify", label: "Verificando precios y alertas...", icon: "✅" },
];

const NON_TERMINAL_STATUSES = new Set(["queued", "pending", "processing", "temporary_error"]);
const SUCCESS_STATUSES = new Set(["processed", "ready", "review_required", "needs_review"]);
const FAILED_STATUSES = new Set(["failed"]);
const REVIEW_STATUSES = new Set(["needs_review", "review_required"]);
const POLL_INTERVAL_MS = 1500;
const POLL_TIMEOUT_MS = 90000;

function sleep(ms) {
  return new Promise((resolve) => window.setTimeout(resolve, ms));
}

export default function UploadCard({
  onUploaded,
  onNavigate,
  onClose,
  initialMode = "document",
  initialDocType = "invoice",
}) {
  const inputRef = useRef(null);
  const mountedRef = useRef(true);
  const [files, setFiles] = useState([]);
  const file = files[0] || null;
  const [supplierName, setSupplierName] = useState("");
  const [docType, setDocType] = useState(initialDocType || "invoice");
  const [documentDate, setDocumentDate] = useState("");
  const [suppliers, setSuppliers] = useState([]);
  const [dragging, setDragging] = useState(false);
  const [submitting, setSubmitting] = useState(false);
  const [processing, setProcessing] = useState(false);
  const [currentAiStep, setCurrentAiStep] = useState(0);
  const [progress, setProgress] = useState(0);
  const [error, setError] = useState("");
  const [success, setSuccess] = useState("");
  const [toast, setToast] = useState(null);
  const [mode, setMode] = useState(initialMode || "document");
  const [rcvNotice, setRcvNotice] = useState("");

  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
    };
  }, []);

  useEffect(() => {
    api("/api/suppliers")
      .then((data) => setSuppliers(data.items || []))
      .catch(() => setSuppliers([]));
  }, []);

  function selectFiles(nextFiles) {
    setError("");
    setSuccess("");
    setFiles(Array.from(nextFiles || []));
  }

  function handleDrop(event) {
    event.preventDefault();
    setDragging(false);
    if (event.dataTransfer.files?.length) selectFiles(event.dataTransfer.files);
  }

  function resetForm() {
    setFiles([]);
    setDocumentDate("");
    if (inputRef.current) inputRef.current.value = "";
  }

  async function waitForDocument(documentId) {
    const startedAt = Date.now();
    let polls = 0;

    while (mountedRef.current) {
      if (Date.now() - startedAt > POLL_TIMEOUT_MS) {
        const error = new Error(
          "El documento sigue procesándose. Puedes reintentar en unos segundos.",
        );
        error.code = "poll_timeout";
        throw error;
      }

      const document = await api(`/api/documents/${documentId}`, { timeoutMs: 15000 });
      if (!mountedRef.current) {
        const error = new Error("cancelled");
        error.code = "cancelled";
        throw error;
      }

      if (FAILED_STATUSES.has(document.status)) {
        const error = new Error(
          document.error_message ||
            "No pudimos procesar el documento. Revisa el archivo e inténtalo de nuevo.",
        );
        error.code = "processing_failed";
        throw error;
      }

      if (SUCCESS_STATUSES.has(document.status)) {
        setCurrentAiStep(2);
        setProgress((current) => Math.max(current, 95));
        return document;
      }

      if (!NON_TERMINAL_STATUSES.has(document.status)) {
        setCurrentAiStep(2);
      }

      polls += 1;
      setCurrentAiStep(polls <= 1 ? 1 : 2);
      setProgress((current) => Math.min(90, Math.max(current, 12 + polls * 10)));
      await sleep(POLL_INTERVAL_MS);
    }

    const error = new Error("cancelled");
    error.code = "cancelled";
    throw error;
  }

  async function resolveRedirectTarget(document) {
    let exceptionsTotal = 0;
    try {
      const exceptions = await api(
        `/api/exceptions?document_id=${encodeURIComponent(document.id)}&status=pending&page_size=1`,
      );
      exceptionsTotal = Number(exceptions?.total || 0);
    } catch {
      exceptionsTotal = 0;
    }

    if (exceptionsTotal > 0 || REVIEW_STATUSES.has(document.status)) {
      return "exceptions";
    }

    let summary = null;
    try {
      summary = await api("/api/dashboard/summary");
    } catch {
      summary = null;
    }

    const savings = Number(summary?.potential_savings ?? summary?.total_savings ?? 0);
    const documents = Number(summary?.documents_total || 0);
    if (savings > 0 || documents >= 2) {
      return "intelligence";
    }
    return "documents";
  }

  function finishProcessed(document, target, message, tone = "success") {
    setProcessing(false);
    setSubmitting(false);
    setProgress(100);
    setSuccess(message);
    setToast({ message, tone });
    resetForm();
    onUploaded?.(document);

    if (onClose) {
      window.setTimeout(() => {
        if (!mountedRef.current) return;
        onClose();
        onNavigate?.(target);
      }, 900);
    }
  }

  async function handleSubmit(event) {
    event.preventDefault();
    if (!file) {
      setError("Selecciona un archivo para continuar.");
      return;
    }

    setSubmitting(true);
    setError("");
    setSuccess("");
    setRcvNotice("");
    setProcessing(false);
    setProgress(0);
    setCurrentAiStep(0);

    try {
      const isBulk = files.length > 1;
      const body = new FormData();
      files.forEach((item) => body.append("file", item));
      body.append("doc_type", docType);
      if (supplierName.trim()) body.append("supplier_name", supplierName.trim());
      if (documentDate) body.append("document_date", documentDate);

      const endpoint = isBulk ? "/api/documents/ingest-bulk" : "/api/documents/ingest";
      const data = await api(endpoint, { method: "POST", body, timeoutMs: 30000 });

      if (!isBulk && data?.rcv_detected) {
        const message =
          data.message ||
          "Detectamos un Registro de Compras y Ventas (RCV) del SII. Te llevamos a Auditoría Express.";
        setSubmitting(false);
        resetForm();
        setRcvNotice(message);
        setToast({ message, tone: "info" });
        if (onClose) {
          window.setTimeout(() => {
            if (!mountedRef.current) return;
            onClose();
            onNavigate?.("audit-express");
          }, 900);
        }
        return;
      }

      if (isBulk) {
        setSubmitting(false);
        resetForm();
        const rcvFiles = (data.results || []).filter((item) => item.rcv_detected).length;
        const message =
          `Lote procesado: ${data.succeeded} de ${data.total} documentos aceptados` +
          (data.failed ? `, ${data.failed} con error.` : ".") +
          (rcvFiles
            ? ` ${rcvFiles} archivo(s) parecen RCV del SII: impórtalos desde Auditoría Express.`
            : "");
        setSuccess(message);
        setToast({ message, tone: data.failed ? "warning" : "success" });
        return;
      }

      const document = data.document;
      if (!document?.id) {
        throw new Error("No pudimos identificar el documento. Inténtalo de nuevo.");
      }

      setSubmitting(false);
      setProcessing(true);
      setCurrentAiStep(1);
      setProgress(10);

      if (data.duplicate) {
        setToast({
          message: "Este documento ya estaba cargado. Verificaremos su estado.",
          tone: "info",
        });
      }

      const finalDocument = await waitForDocument(document.id);
      const target = await resolveRedirectTarget(finalDocument);
      const message = data.duplicate
        ? "Este documento ya estaba cargado y está listo."
        : "Documento procesado correctamente.";
      finishProcessed(finalDocument, target, message, data.duplicate ? "info" : "success");
    } catch (err) {
      if (err?.code === "cancelled") return;
      setProcessing(false);
      setSubmitting(false);
      const message =
        err.code === "timeout"
          ? "La carga superó los 30 segundos. El archivo no se envió; revisa tu conexión e inténtalo otra vez."
          : err.code === "poll_timeout"
            ? err.message
            : err.message || "No se pudo procesar el documento.";
      setError(message);
      setToast({ message, tone: "error" });
    }
  }

  const AIProcessingView = () => (
    <motion.div
      className="ai-processing"
      initial={{ opacity: 0, y: 10 }}
      animate={{ opacity: 1, y: 0 }}
      exit={{ opacity: 0, y: -10 }}
      transition={{ duration: 0.3 }}
    >
      {/* Header con SparkIcon animado */}
      <div className="ai-header">
        <motion.div
          className="ai-spark"
          animate={{ rotate: [0, 360] }}
          transition={{ duration: 3, repeat: Infinity, ease: "linear" }}
        >
          <SparkIcon />
        </motion.div>
        <div className="ai-title">
          <h4>Procesando con IA…</h4>
          <p>Leyendo el documento, ordenando productos y comparando precios</p>
        </div>
      </div>

      {/* Barra de progreso con ondas */}
      <div className="progress-wave">
        <motion.div
          className="progress-track"
          initial={{ width: 0 }}
          animate={{ width: `${progress}%` }}
          transition={{ duration: 0.5, ease: "easeOut" }}
        >
          <div className="progress-fill" />
          <div className="progress-glow" />
        </motion.div>
        <motion.span
          className="progress-pct"
          initial={{ opacity: 0 }}
          animate={{ opacity: 1 }}
          key={progress}
        >
          {progress}%
        </motion.span>
      </div>

      {/* Pasos de IA en tiempo real */}
      <div className="ai-steps">
        {AI_STEPS.map((step, index) => {
          const isActive = index === currentAiStep;
          const isDone = index < currentAiStep;
          return (
            <motion.div
              key={step.key}
              className={`ai-step ${isActive ? "active" : ""} ${isDone ? "done" : ""}`}
              initial={{ opacity: 0, x: -10 }}
              animate={{ opacity: 1, x: 0 }}
              transition={{ delay: index * 0.1, duration: 0.3 }}
            >
              <div className="ai-step-icon">
                {isDone ? (
                  <CheckIcon />
                ) : isActive ? (
                  <motion.span
                    className="spinner"
                    animate={{ rotate: 360 }}
                    transition={{ duration: 1, repeat: Infinity, ease: "linear" }}
                  >
                    {step.icon}
                  </motion.span>
                ) : (
                  <span>{step.icon}</span>
                )}
              </div>
              <span className="ai-step-label">{step.label}</span>
              <motion.div
                className="ai-step-bar"
                initial={{ width: 0 }}
                animate={{ width: isDone ? "100%" : isActive ? "50%" : "0%" }}
                transition={{ duration: 0.4 }}
              />
            </motion.div>
          );
        })}
      </div>

      {/* Mensaje de estado */}
      <motion.p
        className="ai-status"
        initial={{ opacity: 0 }}
        animate={{ opacity: 1 }}
        key={currentAiStep}
      >
        {AI_STEPS[currentAiStep]?.label || "Finalizando…"}
      </motion.p>
    </motion.div>
  );

  return (
    <form className="card upload-card" onSubmit={handleSubmit}>
      <div className="card-head">
        <div>
          <h2>Subir documento</h2>
          <p>Sube cotizaciones, facturas o listas de precios (PDF, XML, Excel/CSV o imagen).</p>
        </div>
      </div>

      <AnimatePresence mode="wait">
        {!processing && !submitting && !(success && onClose) ? (
          <motion.div
            key="upload-form"
            initial={{ opacity: 0, y: 10 }}
            animate={{ opacity: 1, y: 0 }}
            exit={{ opacity: 0, y: -10 }}
            transition={{ duration: 0.25 }}
          >
            <div className="upload-mode">
              <p className="upload-mode-title">¿Qué quieres subir?</p>
              <div className="upload-mode-options">
                <button
                  type="button"
                  className={`upload-mode-option ${mode === "document" ? "active" : ""}`}
                  onClick={() => {
                    setMode("document");
                    setRcvNotice("");
                  }}
                >
                  <strong>Cotización o factura</strong>
                  <small>Con detalle de productos: detecta precios y sobrecostos.</small>
                </button>
                <button
                  type="button"
                  className={`upload-mode-option ${mode === "rcv" ? "active" : ""}`}
                  onClick={() => {
                    setMode("rcv");
                    setRcvNotice("");
                  }}
                >
                  <strong>RCV del SII</strong>
                  <small>
                    Registro de Compras y Ventas: concilia folios y detecta facturas faltantes.
                  </small>
                </button>
              </div>
            </div>

            {rcvNotice ? (
              <div className="alert info">
                <p>{rcvNotice}</p>
                <button
                  type="button"
                  className="button primary small"
                  onClick={() => {
                    onClose?.();
                    onNavigate?.("audit-express");
                  }}
                >
                  <UploadIcon /> Importar RCV en Auditoría Express
                </button>
              </div>
            ) : null}

            {mode === "rcv" ? (
              <div className="upload-rcv-redirect">
                <p>
                  El <strong>Registro de Compras y Ventas (RCV)</strong> se importa desde{" "}
                  <strong>Auditoría Express → Importar RCV</strong>. Ahí leemos el CSV, Excel o PDF
                  del SII, conciliamos folios y detectamos facturas faltantes.
                </p>
                <button
                  type="button"
                  className="button primary"
                  onClick={() => {
                    onClose?.();
                    onNavigate?.("audit-express");
                  }}
                >
                  <UploadIcon /> Ir a Importar RCV
                </button>
              </div>
            ) : (
              <>
                <label
                  className={`dropzone ${dragging ? "dragging" : ""} ${file ? "has-file" : ""}`}
                  onDragOver={(event) => {
                    event.preventDefault();
                    setDragging(true);
                  }}
                  onDragLeave={() => setDragging(false)}
                  onDrop={handleDrop}
                >
                  <input
                    ref={inputRef}
                    type="file"
                    multiple
                    accept=".pdf,.xml,.dte,.xlsx,.xls,.csv,.txt,.png,.jpg,.jpeg,.webp,.tif,.tiff"
                    onChange={(event) => selectFiles(event.target.files)}
                  />
                  <span className="dropzone-icon">
                    <UploadIcon />
                  </span>
                  <span className="dropzone-title">
                    {files.length > 1
                      ? `${files.length} archivos seleccionados`
                      : file
                        ? file.name
                        : "Arrastra uno o m\u00e1s archivos o haz clic para seleccionar"}
                  </span>
                  <span className="dropzone-hint">
                    {files.length > 1 ? "Carga masiva de hasta 50 archivos" : file ? `${(file.size / 1024 / 1024).toFixed(2)} MB` : "Máximo 25 MB por archivo"}
                  </span>
                </label>

                <div className="form-grid">
                  <label className="field">
                    <span>Proveedor</span>
                    <input
                      list="supplier-options"
                      value={supplierName}
                      onChange={(event) => setSupplierName(event.target.value)}
                      placeholder="Nombre del proveedor (opcional)"
                    />
                    <datalist id="supplier-options">
                      {suppliers.map((supplier) => (
                        <option key={supplier.id} value={supplier.name} />
                      ))}
                    </datalist>
                  </label>

                  <label className="field">
                    <span>Tipo de documento</span>
                    <select value={docType} onChange={(event) => setDocType(event.target.value)}>
                      {DOC_TYPES.map((type) => (
                        <option key={type.value} value={type.value}>
                          {type.label}
                        </option>
                      ))}
                    </select>
                  </label>

                  <label className="field">
                    <span>Fecha del documento</span>
                    <input
                      type="date"
                      value={documentDate}
                      onChange={(event) => setDocumentDate(event.target.value)}
                    />
                  </label>
                </div>

                {error ? <div className="alert error">{error}</div> : null}
                {success ? <div className="alert success">{success}</div> : null}

                <div className="card-actions">
                  <span className="muted-note">El archivo queda privado en tu organización.</span>
                  <button
                    type="submit"
                    className="button primary"
                    disabled={submitting || !file}
                  >
                    {submitting ? "Subiendo..." : files.length > 1 ? "Procesar lote" : "Procesar documento"}
                  </button>
                </div>
              </>
            )}
          </motion.div>
        ) : null}

        {processing ? <AIProcessingView key="ai-processing" /> : null}

        {submitting && !processing ? (
          <motion.div
            key="submitting"
            className="submitting-view"
            initial={{ opacity: 0 }}
            animate={{ opacity: 1 }}
            exit={{ opacity: 0 }}
          >
            <motion.div
              className="spinner-ring"
              animate={{ rotate: 360 }}
              transition={{ duration: 1.2, repeat: Infinity, ease: "linear" }}
            >
              <SparkIcon />
            </motion.div>
            <p>Subiendo archivo…</p>
          </motion.div>
        ) : null}

        {success && !processing && !submitting ? (
          <motion.div
            key="success"
            className="success-view"
            initial={{ opacity: 0, scale: 0.95 }}
            animate={{ opacity: 1, scale: 1 }}
            exit={{ opacity: 0, scale: 0.95 }}
          >
            <motion.div
              className="success-check"
              animate={{
                scale: [0, 1.2, 1],
                pathLength: [0, 1],
              }}
              transition={{ duration: 0.6, ease: "easeOut" }}
            >
              <CheckIcon size={32} />
            </motion.div>
            <p className="success-message">{success}</p>
          </motion.div>
        ) : null}
      </AnimatePresence>
      <Toast message={toast?.message} tone={toast?.tone} onClose={() => setToast(null)} />
    </form>
  );
}
