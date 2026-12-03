from __future__ import annotations

import hashlib
from datetime import date
from pathlib import Path
from typing import Literal
from uuid import UUID, uuid4

import filetype
from fastapi import APIRouter, BackgroundTasks, Depends, File, Form, HTTPException, Query, UploadFile, status
from fastapi.responses import Response
from psycopg.errors import UniqueViolation

from src.api.deps import CurrentUser, rate_limit, require_roles
from src.core.config import settings
from src.core.logging import get_logger
from src.db import repositories
from src.db.pool import get_pool
from src.parsers.extractors.tabular import extract_tabular_document
from src.schemas.documents import (
    DocumentIngestResponse,
    DocumentListResponse,
    DocumentOut,
    ReprocessResponse,
)
from src.services import ai_usage_service, document_service, storage_service
from src.services.export_service import build_excel, build_pdf

logger = get_logger(__name__)
router = APIRouter(prefix="/api/documents", tags=["documents"])

ALLOWED_EXTENSIONS = {
    ".pdf",
    ".xml",
    ".dte",
    ".xlsx",
    ".xls",
    ".csv",
    ".txt",
    ".png",
    ".jpg",
    ".jpeg",
    ".webp",
    ".tif",
    ".tiff",
}
ALLOWED_DOC_TYPES = {"quote", "invoice", "price_list"}
TABULAR_RCV_SUFFIXES = {".csv", ".txt", ".xlsx", ".xls", ".pdf"}
MIN_RCV_DOCUMENT_ROWS = 3
RCV_FILENAME_HINTS = ("rcv", "registro", "compras", "ventas", "sii")


def _document_out(row: dict) -> DocumentOut:
    return DocumentOut.model_validate(row)


def _detect_rcv_type(content: bytes, filename: str) -> str | None:
    """Detecta si un archivo es un Registro de Compras y Ventas (RCV) del SII.

    Marca como RCV cuando hay varios documentos o cuando el nombre del archivo
    confirma que se trata de un registro del SII, evitando confundir una factura
    individual con un RCV completo.
    """
    if Path(filename).suffix.lower() not in TABULAR_RCV_SUFFIXES:
        return None
    try:
        parsed = extract_tabular_document(content, filename)
    except Exception:  # noqa: BLE001
        return None
    if not parsed:
        return None
    _, metadata = parsed
    if metadata.get("rcv_type") != "document":
        return None
    rows = metadata.get("document_rows") or []
    if not rows:
        return None
    normalized_name = Path(filename).stem.lower()
    has_rcv_name = any(hint in normalized_name for hint in RCV_FILENAME_HINTS)
    if len(rows) < MIN_RCV_DOCUMENT_ROWS and not has_rcv_name:
        return None
    return "document"


@router.post("/ingest", response_model=DocumentIngestResponse, status_code=status.HTTP_202_ACCEPTED)
async def ingest_document(
    background_tasks: BackgroundTasks,
    file: UploadFile = File(...),
    supplier_id: UUID | None = Form(default=None),
    supplier_name: str | None = Form(default=None, max_length=200),
    doc_type: str = Form(default="quote"),
    document_date: str | None = Form(default=None, max_length=40),
    user: dict = Depends(require_roles("owner", "admin", "analyst", "user")),
    _: None = Depends(rate_limit("document_ingest", "document_ingest_rate_limit_per_minute")),
):
    if doc_type not in ALLOWED_DOC_TYPES:
        raise HTTPException(status_code=422, detail="doc_type debe ser quote, invoice o price_list")

    filename = file.filename or "documento"
    suffix = Path(filename).suffix.lower()
    if suffix not in ALLOWED_EXTENSIONS:
        raise HTTPException(
            status_code=status.HTTP_415_UNSUPPORTED_MEDIA_TYPE,
            detail=f"Formato no permitido: {suffix or 'sin extensión'}",
        )

    content = await file.read(settings.max_upload_bytes + 1)
    if not content:
        raise HTTPException(status_code=400, detail="El archivo está vacío")
    if len(content) > settings.max_upload_bytes:
        raise HTTPException(
            status_code=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE,
            detail=f"El archivo supera el límite de {settings.max_upload_mb} MB",
        )

    kind = filetype.guess(content)
    try:
        mime_type = storage_service.resolve_upload_mime(
            filename,
            kind.mime if kind else None,
            file.content_type,
        )
    except ValueError as exc:
        raise HTTPException(
            status_code=status.HTTP_415_UNSUPPORTED_MEDIA_TYPE,
            detail=str(exc),
        ) from exc
    file_hash = hashlib.sha256(content).hexdigest()

    if _detect_rcv_type(content, filename) == "document":
        return DocumentIngestResponse(
            success=False,
            document=None,
            rcv_detected=True,
            rcv_type="document",
            message=(
                "Seleccionaste Cotización o Factura, pero este archivo parece un Registro de "
                "Compras y Ventas (RCV) del SII. Impórtalo desde Auditoría Express → Importar RCV "
                "para conciliar folios y detectar facturas faltantes."
            ),
        )

    async with get_pool().connection() as conn:
        duplicate = await repositories.get_document_by_hash(conn, user["org_id"], file_hash)
        if duplicate:
            return DocumentIngestResponse(
                success=True,
                document=_document_out(duplicate),
                duplicate=True,
            )

        resolved_supplier_id = None
        if supplier_id:
            supplier = await repositories.get_supplier(conn, user["org_id"], supplier_id)
            if supplier is None:
                raise HTTPException(status_code=404, detail="Proveedor no encontrado")
            resolved_supplier_id = supplier["id"]
        elif supplier_name and supplier_name.strip():
            supplier = await repositories.get_or_create_supplier(
                conn,
                org_id=user["org_id"],
                name=supplier_name,
            )
            resolved_supplier_id = supplier["id"]

    async with get_pool().connection() as conn:
        billing = await repositories.get_billing(conn, user["org_id"])
    if billing["usage"]["exceeded"]:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Alcanzaste el límite de documentos de tu plan. Actualiza tu suscripción para continuar.",
        )

    async with get_pool().connection() as conn:
        if await ai_usage_service.quota_exceeded(conn, user["org_id"], kind="document_extraction"):
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Alcanzaste el límite mensual de uso de IA. Actualiza tu suscripción para continuar.",
            )

    document_id = uuid4()
    storage_path = await storage_service.save_document(
        org_id=user["org_id"],
        document_id=document_id,
        filename=filename,
        content=content,
        mime_type=mime_type,
    )

    metadata = {}
    if document_date:
        try:
            metadata["requested_document_date"] = date.fromisoformat(document_date).isoformat()
        except ValueError:
            metadata["requested_document_date"] = document_date

    try:
        async with get_pool().connection() as conn:
            await repositories.create_document(
                conn,
                document_id=document_id,
                org_id=user["org_id"],
                supplier_id=resolved_supplier_id,
                uploaded_by=user["id"],
                original_filename=filename,
                storage_path=storage_path,
                file_hash=file_hash,
                mime_type=mime_type,
                file_size_bytes=len(content),
                doc_type=doc_type,
                metadata=metadata,
            )
            row = await repositories.get_document(conn, user["org_id"], document_id)
    except UniqueViolation:
        async with get_pool().connection() as conn:
            row = await repositories.get_document_by_hash(conn, user["org_id"], file_hash)
        if row is None:
            raise
        return DocumentIngestResponse(success=True, document=_document_out(row), duplicate=True)

    if row is None:
        raise HTTPException(status_code=500, detail="No se pudo registrar el documento")

    if settings.process_in_background:
        background_tasks.add_task(document_service.process_document, document_id)

    return DocumentIngestResponse(success=True, document=_document_out(row), duplicate=False)


@router.post("/ingest-bulk", status_code=status.HTTP_202_ACCEPTED)
async def ingest_documents_bulk(
    background_tasks: BackgroundTasks,
    files: list[UploadFile] = File(...),
    supplier_id: UUID | None = Form(default=None),
    supplier_name: str | None = Form(default=None, max_length=200),
    doc_type: str = Form(default="quote"),
    document_date: str | None = Form(default=None, max_length=40),
    user: dict = Depends(require_roles("owner", "admin", "analyst", "user")),
    _: None = Depends(rate_limit("document_ingest", "document_ingest_rate_limit_per_minute")),
):
    if not files:
        raise HTTPException(status_code=400, detail="Selecciona al menos un archivo.")
    if len(files) > 50:
        raise HTTPException(status_code=400, detail="Puedes cargar hasta 50 archivos por lote.")

    results = []
    for current in files:
        filename = current.filename or "documento"
        try:
            response = await ingest_document(
                background_tasks=background_tasks,
                file=current,
                supplier_id=supplier_id,
                supplier_name=supplier_name,
                doc_type=doc_type,
                document_date=document_date,
                user=user,
                _=None,
            )
            if response.rcv_detected:
                results.append(
                    {
                        "filename": filename,
                        "success": False,
                        "status_code": 422,
                        "error": response.message,
                        "rcv_detected": True,
                    }
                )
                continue
            results.append(
                {
                    "filename": filename,
                    "success": True,
                    "duplicate": bool(response.duplicate),
                    "document": response.document.model_dump(mode="json"),
                }
            )
        except HTTPException as exc:
            results.append(
                {
                    "filename": filename,
                    "success": False,
                    "status_code": exc.status_code,
                    "error": exc.detail,
                }
            )

    succeeded = sum(1 for item in results if item["success"])
    return {
        "success": succeeded > 0,
        "total": len(results),
        "succeeded": succeeded,
        "failed": len(results) - succeeded,
        "results": results,
    }


@router.get("", response_model=DocumentListResponse)
async def list_documents(
    user: CurrentUser,
    status_filter: str | None = Query(default=None, alias="status"),
    supplier_id: UUID | None = Query(default=None),
    doc_type: str | None = Query(default=None),
    search: str | None = Query(default=None, max_length=100),
    page: int = Query(default=1, ge=1),
    page_size: int = Query(default=20, ge=1, le=100),
):
    async with get_pool().connection() as conn:
        result = await repositories.list_documents(
            conn,
            user["org_id"],
            status=status_filter,
            supplier_id=supplier_id,
            doc_type=doc_type,
            search=search,
            page=page,
            page_size=page_size,
        )
    return DocumentListResponse(
        items=[_document_out(row) for row in result["items"]],
        total=result["total"],
        page=result["page"],
        page_size=result["page_size"],
    )


@router.get("/{document_id}", response_model=DocumentOut)
async def get_document(document_id: UUID, user: CurrentUser):
    async with get_pool().connection() as conn:
        row = await repositories.get_document(conn, user["org_id"], document_id)
    if row is None:
        raise HTTPException(status_code=404, detail="Documento no encontrado")
    return _document_out(row)


@router.get("/{document_id}/file")
async def download_original(document_id: UUID, user: CurrentUser):
    async with get_pool().connection() as conn:
        row = await repositories.get_document(conn, user["org_id"], document_id)
    if row is None:
        raise HTTPException(status_code=404, detail="Documento no encontrado")
    try:
        content = await storage_service.read_document(row["storage_path"])
    except Exception as exc:
        logger.exception("No se pudo leer el documento %s", document_id)
        raise HTTPException(status_code=502, detail="No se pudo recuperar el archivo original") from exc
    filename = Path(row.get("original_filename") or f"documento-{document_id}").name
    return Response(
        content=content,
        media_type=row.get("mime_type") or "application/octet-stream",
        headers={"Content-Disposition": f'attachment; filename="{filename}"'},
    )


@router.get("/{document_id}/export")
async def export_processed_document(
    document_id: UUID,
    user: CurrentUser,
    fmt: Literal["xlsx", "pdf"] = Query(default="xlsx", alias="format"),
):
    async with get_pool().connection() as conn:
        document = await repositories.get_document(conn, user["org_id"], document_id)
        if document is None:
            raise HTTPException(status_code=404, detail="Documento no encontrado")
        result = await repositories.list_items(
            conn,
            user["org_id"],
            document_id=document_id,
            page=1,
            page_size=5000,
        )
        await repositories.record_audit_event(
            conn,
            org_id=user["org_id"],
            user_id=user["id"],
            action="document.export",
            entity_type="document",
            entity_id=str(document_id),
            metadata={"format": fmt, "rows": len(result["items"])},
        )

    headers = [
        "Fecha",
        "Proveedor",
        "SKU",
        "Descripción",
        "Unidad original",
        "Cantidad",
        "Precio original",
        "Precio normalizado",
        "Unidad base",
        "Confianza",
        "Estado",
    ]
    rows = [
        [
            str(row.get("price_date") or "")[:10],
            row.get("supplier_name") or "Sin proveedor",
            row.get("sku") or "",
            row.get("original_description") or "",
            row.get("original_unit") or "",
            row.get("quantity") or "",
            f"{row.get('currency') or ''} {float(row.get('original_unit_price') or 0):,.2f}".strip(),
            f"{row.get('currency') or ''} {float(row.get('normalized_unit_price') or 0):,.2f}".strip(),
            row.get("base_unit") or "",
            f"{round(float(row.get('confidence') or 0) * 100)}%",
            row.get("review_status") or "",
        ]
        for row in result["items"]
    ]
    subtitle = (
        f"NEXORA · {document.get('original_filename') or document_id} · "
        f"{len(rows)} ítems · Generado el {date.today().isoformat()}"
    )
    if fmt == "pdf":
        content = build_pdf("Documento procesado", subtitle, headers, rows)
        media_type = "application/pdf"
        extension = "pdf"
    else:
        content = build_excel("Documento procesado", headers, rows)
        media_type = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        extension = "xlsx"

    stem = Path(document.get("original_filename") or f"documento-{document_id}").stem or "documento"
    filename = f"{stem}-procesado.{extension}"
    return Response(
        content=content,
        media_type=media_type,
        headers={"Content-Disposition": f'attachment; filename="{filename}"'},
    )


@router.post("/{document_id}/reprocess", response_model=ReprocessResponse)
async def reprocess_document(
    document_id: UUID,
    background_tasks: BackgroundTasks,
    user: dict = Depends(require_roles("owner", "admin", "analyst", "user")),
    _: None = Depends(rate_limit("document_reprocess", "document_reprocess_rate_limit_per_minute")),
):
    async with get_pool().connection() as conn:
        existing = await repositories.get_document(conn, user["org_id"], document_id)
        if existing is None:
            raise HTTPException(status_code=404, detail="Documento no encontrado")
        if existing["status"] == "processing":
            raise HTTPException(status_code=409, detail="El documento ya se está procesando")
        if await ai_usage_service.quota_exceeded(conn, user["org_id"], kind="document_extraction"):
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Alcanzaste el límite mensual de uso de IA. Actualiza tu suscripción para continuar.",
            )
        row = await repositories.reset_document_for_reprocess(
            conn,
            org_id=user["org_id"],
            document_id=document_id,
        )

    if row is None:
        raise HTTPException(status_code=404, detail="Documento no encontrado")

    if settings.process_in_background:
        background_tasks.add_task(document_service.process_document, document_id)

    refreshed = await _get_document_any(org_id=user["org_id"], document_id=document_id)
    return ReprocessResponse(success=True, document=_document_out(refreshed or row))


async def _get_document_any(*, org_id: UUID, document_id: UUID) -> dict | None:
    async with get_pool().connection() as conn:
        return await repositories.get_document(conn, org_id, document_id)
