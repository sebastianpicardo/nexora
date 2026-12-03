from __future__ import annotations

import csv
import io
import logging
import re
import unicodedata
from pathlib import Path

import pandas as pd
import pdfplumber

from src.core.errors import ExtractionError
from src.parsers.extractors.base import ExtractedContent
from src.parsers.schemas import ExtractedDocument, ExtractedItem

logger = logging.getLogger(__name__)

MAX_ROWS_PER_SHEET = 5000
MAX_SHEETS = 20
MAX_IMPORT_ROWS = 20_000
MAX_IMPORT_SHEETS = 30

COLUMN_SYNONYMS: dict[str, set[str]] = {
    "sku": {"sku", "codigo", "cod", "codigo producto", "cod producto", "referencia", "ref", "articulo", "id"},
    "description": {"descripcion", "detalle", "producto", "nombre", "item", "glosa", "desc", "nombre producto"},
    "unit": {"unidad", "um", "unidad medida", "unidad de medida", "medida", "formato", "envase"},
    "quantity": {"cantidad", "qty", "cant", "unidades", "cantidad vendida", "cantidad comprada"},
    "unit_price": {
        "precio unitario",
        "precio unit",
        "p unitario",
        "valor unitario",
        "unitario",
        "precio neto",
        "neto unitario",
        "costo unitario",
        "precio",
        "costo",
    },
    "line_total": {
        "total linea",
        "total de linea",
        "total",
        "monto",
        "valor total",
        "importe",
        "precio total",
        "subtotal linea",
    },
    "currency": {"moneda", "currency"},
    "price_date": {"fecha", "fecha documento", "fecha emision", "fecha compra"},
    "package_size": {"contenido", "cantidad por caja", "pack", "medida envase", "tamano"},
    "supplier_name": {"proveedor", "razon social", "nombre proveedor"},
    "supplier_tax_id": {"rut", "rut proveedor", "rut emisor"},
    "document_number": {"folio", "numero", "numero documento", "nro", "factura", "boleta"},
}

RCV_DOCUMENT_SYNONYMS: dict[str, set[str]] = {
    "folio": {
        "folio",
        "n folio",
        "no folio",
        "nro folio",
        "n documento",
        "nro documento",
        "numero",
        "nro",
        "num",
        "numero documento",
        "numero de documento",
        "nro doc",
    },
    "tipo_doc": {
        "tipo doc",
        "tipo documento",
        "tipo dte",
        "tipo de documento",
        "tdoc",
        "tipo",
    },
    "fecha": {
        "fecha",
        "fecha emision",
        "fecha documento",
        "fecha de emision",
        "fecha docto",
        "fecha doc",
    },
    "rut": {
        "rut",
        "r u t",
        "rut proveedor",
        "rut emisor",
        "rut del proveedor",
        "rut de proveedor",
        "rut del emisor",
    },
    "supplier": {
        "razon social",
        "proveedor",
        "nombre proveedor",
        "nombre",
        "razon social proveedor",
        "razon social del proveedor",
    },
    "net": {
        "neto",
        "monto neto",
        "monto neto afecto",
        "neto afecto",
        "monto neto de la compra",
        "neto de la compra",
    },
    "tax": {"iva", "monto iva", "iva recuperable", "iva 19"},
    "total": {
        "total",
        "monto total",
        "monto",
        "total documento",
        "total de la compra",
        "monto total de la compra",
    },
}

_HEADER_PERCENT_RE = re.compile(r"\b\d+(?:[.,]\d+)?\s*%")
_HEADER_PARENS_RE = re.compile(r"\([^)]*\)")


def _normalize_header(value: object) -> str:
    text = unicodedata.normalize("NFKD", str(value or "")).encode("ascii", "ignore").decode("ascii")
    text = re.sub(r"[^a-zA-Z0-9]+", " ", text)
    return " ".join(text.strip().lower().split())


def _canonical_header(value: object) -> str:
    """Normaliza texto de encabezado quitando unidades y anotaciones.

    Ejemplos: ``Total (CLP)`` -> ``total``; ``IVA 19%`` -> ``iva``.
    """
    text = str(value or "")
    text = _HEADER_PARENS_RE.sub(" ", text)
    text = _HEADER_PERCENT_RE.sub(" ", text)
    return _normalize_header(text)


def _header_matches(normalized: str, canonical: str, synonyms: set[str]) -> bool:
    if normalized in synonyms or canonical in synonyms:
        return True
    compact = canonical.replace(" ", "")
    return any(compact == synonym.replace(" ", "") for synonym in synonyms)


def _clean_cell(value: object) -> str:
    if value is None:
        return ""
    try:
        if pd.isna(value):
            return ""
    except (TypeError, ValueError):
        pass
    return str(value).strip()


def _parse_money(value: object) -> float | None:
    text = _clean_cell(value)
    if not text:
        return None
    text = re.sub(r"[^\d,.\-]", "", text)
    if not text:
        return None
    if "," in text and "." in text:
        text = text.replace(".", "").replace(",", ".")
    elif "," in text:
        text = text.replace(",", ".")
    elif text.count(".") > 1:
        text = text.replace(".", "")
    try:
        return round(float(text), 2)
    except ValueError:
        return None


def _map_field_row(row: list[object], fields: dict[str, set[str]]) -> dict[str, int]:
    mapping: dict[str, int] = {}
    for index, cell in enumerate(row):
        normalized = _normalize_header(cell)
        canonical = _canonical_header(cell)
        if not normalized and not canonical:
            continue
        for field, synonyms in fields.items():
            if field not in mapping and _header_matches(normalized, canonical, synonyms):
                mapping[field] = index
                break
    return mapping


def _map_rcv_header(row: list[object]) -> dict[str, int] | None:
    mapping = _map_field_row(row, RCV_DOCUMENT_SYNONYMS)
    return mapping if mapping else None


def _map_header_row(row: list[object]) -> dict[str, int] | None:
    """Mapea una fila de encabezado combinando sinónimos de ítems y de documentos RCV."""
    mapping = _map_field_row(row, COLUMN_SYNONYMS)
    mapping.update(_map_field_row(row, RCV_DOCUMENT_SYNONYMS))
    return mapping if mapping else None


def _looks_like_item_header(mapping: dict[str, int]) -> bool:
    return "description" in mapping and ("unit_price" in mapping or "line_total" in mapping)


def _looks_like_rcv_document(mapping: dict[str, int]) -> bool:
    """Detecta si el encabezado corresponde a un RCV de documentos (folios/DTE)."""
    return "folio" in mapping and bool({"total", "net", "tax"} & set(mapping))


def _merge_header_rows(current: list[object], following: list[object]) -> list[str]:
    width = max(len(current), len(following))
    merged: list[str] = []
    for index in range(width):
        left = _clean_cell(current[index]) if index < len(current) else ""
        right = _clean_cell(following[index]) if index < len(following) else ""
        merged.append(f"{left} {right}".strip())
    return merged


def _find_rcv_document_header(frame: pd.DataFrame) -> tuple[int, dict[str, int]] | None:
    best: tuple[int, dict[str, int], int] | None = None
    for index in range(min(len(frame), 30)):
        row = [_clean_cell(cell) for cell in frame.iloc[index].tolist()]
        candidates = [row]
        if index + 1 < len(frame):
            following = [_clean_cell(cell) for cell in frame.iloc[index + 1].tolist()]
            candidates.append(_merge_header_rows(row, following))
        for candidate in candidates:
            mapping = _map_rcv_header(candidate)
            if mapping is None or not _looks_like_rcv_document(mapping):
                continue
            score = len(mapping)
            if best is None or score > best[2]:
                best = (index, mapping, score)
    if best is None:
        return None
    return best[0], best[1]


def _find_header(frame: pd.DataFrame) -> tuple[int, dict[str, int]] | None:
    best: tuple[int, dict[str, int], int] | None = None
    for index in range(min(len(frame), 30)):
        row = [_clean_cell(cell) for cell in frame.iloc[index].tolist()]
        candidates = [row]
        if index + 1 < len(frame):
            following = [_clean_cell(cell) for cell in frame.iloc[index + 1].tolist()]
            candidates.append(_merge_header_rows(row, following))
        for candidate in candidates:
            mapping = _map_header_row(candidate)
            if mapping is None:
                continue
            if _looks_like_item_header(mapping) or _looks_like_rcv_document(mapping):
                score = len(mapping)
                if best is None or score > best[2]:
                    best = (index, mapping, score)
    if best is None:
        return None
    return best[0], best[1]


def _cell(row: pd.Series, mapping: dict[str, int], field: str) -> object:
    index = mapping.get(field)
    if index is None or index >= len(row):
        return None
    value = row.iloc[index]
    try:
        if pd.isna(value):
            return None
    except (TypeError, ValueError):
        pass
    if isinstance(value, str):
        value = value.strip()
        return value or None
    return value


def _cell_from_list(row: list, mapping: dict[str, int], field: str) -> str:
    index = mapping.get(field)
    if index is None or index >= len(row):
        return ""
    return _clean_cell(row[index])


def _normalize_folio(value: object) -> str:
    text = _clean_cell(value)
    if not text:
        return ""
    # Excel suele devolver los folios numéricos como "1001.0".
    if re.fullmatch(r"\d+\.0+", text):
        text = text.split(".", 1)[0]
    return text.strip()


def _is_note_row(values: list, mapping: dict[str, int]) -> bool:
    folio = _normalize_header(_cell_from_list(values, mapping, "folio"))
    if not folio:
        return True
    if re.match(r"^(nota|observacion|resumen|total|subtotal|sin informacion)\b", folio):
        return True
    if folio.startswith("folio ") and _parse_money(_cell_from_list(values, mapping, "total")) is None:
        return True
    return False


def _row_to_item(row: pd.Series, mapping: dict[str, int], sheet_index: int) -> ExtractedItem | None:
    description = str(_cell(row, mapping, "description") or "").strip()
    if not description or "total" in _normalize_header(description):
        return None
    return ExtractedItem(
        sku=str(_cell(row, mapping, "sku") or "").strip() or None,
        description=description,
        quantity=_cell(row, mapping, "quantity"),
        unit=str(_cell(row, mapping, "unit") or "").strip() or None,
        unit_price=_cell(row, mapping, "unit_price"),
        line_total=_cell(row, mapping, "line_total"),
        currency=_cell(row, mapping, "currency"),
        package_size=_cell(row, mapping, "package_size"),
        price_date=_cell(row, mapping, "price_date"),
        confidence=0.98,
        evidence_text=description[:500],
        page=sheet_index,
    )


def _row_to_rcv_document(row: list, mapping: dict[str, int], sheet_index: int) -> dict | None:
    if _is_note_row(row, mapping):
        return None
    folio = _normalize_folio(_cell_from_list(row, mapping, "folio"))
    if not folio or _normalize_header(folio) == "folio":
        return None
    total = _parse_money(_cell_from_list(row, mapping, "total"))
    net = _parse_money(_cell_from_list(row, mapping, "net"))
    tax = _parse_money(_cell_from_list(row, mapping, "tax"))
    if total is None and net is None and tax is None:
        return None
    return {
        "sheet": sheet_index,
        "folio": folio,
        "tipo_doc": _cell_from_list(row, mapping, "tipo_doc"),
        "rut_emisor": _cell_from_list(row, mapping, "rut"),
        "razon_social": _cell_from_list(row, mapping, "supplier"),
        "fecha_documento": _cell_from_list(row, mapping, "fecha"),
        "neto": net,
        "iva": tax,
        "total": total,
    }


def _read_pdf_frames(content: bytes) -> list[tuple[str, pd.DataFrame]]:
    """Extrae tablas de un PDF (p. ej. RCV tabular del SII) como DataFrames.

    Cada tabla detectada por ``pdfplumber`` se trata como una "hoja" independiente,
    de modo que el resto del pipeline reutiliza la detección de encabezados y el
    mapeo de columnas por sinónimos.
    """
    frames: list[tuple[str, pd.DataFrame]] = []
    try:
        with pdfplumber.open(io.BytesIO(content)) as pdf:
            for page_index, page in enumerate(pdf.pages, start=1):
                for table_index, table in enumerate(page.extract_tables() or [], start=1):
                    rows = [
                        [_clean_cell(cell) for cell in row]
                        for row in table
                    ]
                    rows = [row for row in rows if any(cell for cell in row)]
                    if not rows:
                        continue
                    frames.append(
                        (f"página {page_index}.{table_index}", pd.DataFrame(rows))
                    )
                    if len(frames) >= MAX_IMPORT_SHEETS:
                        return frames
    except Exception as exc:  # noqa: BLE001
        logger.warning("No se pudieron leer tablas del PDF: %s", exc)
        return []
    return frames


def _read_pdf_text_frames(content: bytes) -> list[tuple[str, pd.DataFrame]]:
    """Fallback para PDFs sin tablas detectables: conserva columnas por espaciado."""
    frames: list[tuple[str, pd.DataFrame]] = []
    try:
        with pdfplumber.open(io.BytesIO(content)) as pdf:
            for page_index, page in enumerate(pdf.pages, start=1):
                text = page.extract_text(layout=True) or page.extract_text() or ""
                rows = []
                for line in text.splitlines():
                    if not line.strip():
                        continue
                    cells = [_clean_cell(cell) for cell in re.split(r"\s{2,}|\t", line.strip())]
                    if cells:
                        rows.append(cells)
                if rows:
                    frames.append((f"página {page_index} (texto)", pd.DataFrame(rows)))
    except Exception as exc:  # noqa: BLE001
        logger.warning("No se pudo leer texto del PDF: %s", exc)
        return []
    return frames


def extract_tabular_document(content: bytes, filename: str) -> tuple[ExtractedDocument, dict] | None:
    """Importa Excel/CSV/PDF de forma determinística sin enviar filas al LLM.

    Detecta la fila de encabezado y mapea columnas por sinónimos. Soporta dos formatos:

    - RCV de documentos (folios/DTE): ``folio``, ``tipo_dte``, ``rut_emisor``,
      ``razon_social``, ``fecha_documento``, ``neto``, ``iva``, ``total``. Las filas
      parseadas se devuelven en ``metadata["document_rows"]``.
    - RCV de ítems/productos: descripción, SKU, cantidad, precio unitario, total.
      Las filas se exponen como ``ExtractedDocument.items``.

    Devuelve ``(ExtractedDocument, metadata)`` o ``None`` si no encuentra un formato
    tabular reconocible (para caer al extractor generativo).
    """
    suffix = Path(filename).suffix.lower()
    frames: list[tuple[str, pd.DataFrame]] = []
    total_sheets = 1
    try:
        if suffix in {".csv", ".txt"}:
            frames.append((filename, _read_csv(content)))
        elif suffix == ".pdf":
            frames = _read_pdf_frames(content)
            if not frames:
                frames = _read_pdf_text_frames(content)
            total_sheets = len(frames)
            if not frames:
                return None
        else:
            excel = pd.ExcelFile(io.BytesIO(content))
            sheet_names = list(excel.sheet_names)
            total_sheets = len(sheet_names)
            for sheet_name in sheet_names[:MAX_IMPORT_SHEETS]:
                frames.append((sheet_name, excel.parse(sheet_name, header=None, dtype=str)))
    except Exception:
        return None

    items: list[ExtractedItem] = []
    document_rows: list[dict] = []
    processed = 0
    total_rows = 0
    skipped_rows = 0
    truncated = False
    used_sheets = 0
    supplier_name = None
    supplier_tax_id = None
    document_number = None
    rcv_type: str | None = None
    header_fields: set[str] = set()

    for sheet_index, (_sheet_name, frame) in enumerate(frames, start=1):
        if frame.empty:
            continue
        header = _find_header(frame)
        if header is None:
            continue
        header_index, mapping = header
        header_fields.update(mapping)
        # Prioriza ítems cuando hay descripción + precio; si no, trata como RCV de documentos.
        if _looks_like_item_header(mapping):
            sheet_type = "item"
        elif _looks_like_rcv_document(mapping):
            sheet_type = "document"
        else:
            continue
        rcv_type = rcv_type or sheet_type
        used_sheets += 1
        body = frame.iloc[header_index + 1 :]
        total_rows += len(body)

        for _, row in body.iterrows():
            if processed >= MAX_IMPORT_ROWS:
                truncated = True
                break
            if sheet_type == "document":
                doc = _row_to_rcv_document(row.tolist(), mapping, sheet_index)
                if doc is None:
                    skipped_rows += 1
                    continue
                document_rows.append(doc)
                supplier_name = supplier_name or (doc["razon_social"] or None)
                supplier_tax_id = supplier_tax_id or (doc["rut_emisor"] or None)
                document_number = document_number or (doc["folio"] or None)
            else:
                item = _row_to_item(row, mapping, sheet_index)
                if item is None:
                    skipped_rows += 1
                    continue
                items.append(item)
                supplier_name = supplier_name or (
                    str(_cell(row, mapping, "supplier_name") or "").strip() or None
                )
                supplier_tax_id = supplier_tax_id or (
                    str(_cell(row, mapping, "supplier_tax_id") or "").strip() or None
                )
                document_number = document_number or (
                    str(_cell(row, mapping, "document_number") or "").strip() or None
                )
            processed += 1
        if truncated:
            break

    if not items and not document_rows:
        return None

    notes = [f"Importación tabular determinística: {processed} filas procesadas."]
    warnings: list[str] = []
    if skipped_rows:
        notes.append(
            f"Se omitieron {skipped_rows} filas sin folio o monto válido (notas o resúmenes)."
        )
        warnings.append(f"Se omitieron {skipped_rows} filas sin folio o monto válido.")
    if truncated:
        notes.append(
            f"El archivo supera el límite de {MAX_IMPORT_ROWS} filas por importación. "
            "Se procesó el primer lote; divide el archivo o usa el importador RCV por lotes."
        )
        warnings.append(f"El archivo supera el límite de {MAX_IMPORT_ROWS} filas.")
    if total_sheets > MAX_IMPORT_SHEETS:
        notes.append(f"Se procesaron solo las primeras {MAX_IMPORT_SHEETS} hojas del archivo.")
        warnings.append(f"Se procesaron solo las primeras {MAX_IMPORT_SHEETS} hojas.")
    extraction = ExtractedDocument(
        supplier_name=supplier_name,
        supplier_tax_id=supplier_tax_id,
        document_number=document_number,
        items=items,
        confidence=0.98,
        notes=" ".join(notes),
    )
    metadata = {
        "processed_rows": processed,
        "total_rows": total_rows,
        "skipped_rows": skipped_rows,
        "truncated": truncated,
        "sheets": used_sheets,
        "warnings": warnings,
        "importer": "deterministic_tabular",
        "rcv_type": rcv_type,
        "header_fields": sorted(header_fields),
        "document_rows": document_rows,
    }
    return extraction, metadata


def _dataframe_to_text(frame: pd.DataFrame) -> str:
    clean = frame.dropna(how="all").dropna(axis=1, how="all")
    if clean.empty:
        return ""
    clean = clean.head(MAX_ROWS_PER_SHEET)
    return clean.to_csv(sep="|", index=False, header=False)


def _read_csv(content: bytes) -> pd.DataFrame:
    text = None
    for encoding in ("utf-8-sig", "utf-8", "latin-1"):
        try:
            text = content.decode(encoding)
            break
        except UnicodeDecodeError:
            continue
    if text is None:
        raise ExtractionError("No se pudo decodificar el CSV.")

    try:
        dialect = csv.Sniffer().sniff(text[:8192], delimiters=",;\t|")
        separator = dialect.delimiter
    except csv.Error:
        separator = ","

    try:
        return pd.read_csv(
            io.StringIO(text),
            sep=separator,
            header=None,
            dtype=str,
            keep_default_na=False,
        )
    except Exception:
        return pd.read_csv(
            io.StringIO(text),
            sep=None,
            engine="python",
            header=None,
            dtype=str,
            keep_default_na=False,
        )


def extract_tabular(content: bytes, filename: str) -> ExtractedContent:
    suffix = Path(filename).suffix.lower()
    sections: list[str] = []
    sheets = 0

    try:
        if suffix in {".csv", ".txt"}:
            frame = _read_csv(content)
            text = _dataframe_to_text(frame)
            if text:
                sections.append(f"## Archivo: {filename}\n{text}")
            sheets = 1
        else:
            excel = pd.ExcelFile(io.BytesIO(content))
            for sheet_name in excel.sheet_names[:MAX_SHEETS]:
                frame = excel.parse(sheet_name, header=None, dtype=str)
                text = _dataframe_to_text(frame)
                if text:
                    sections.append(f"## Hoja: {sheet_name}\n{text}")
                sheets += 1
    except Exception as exc:
        raise ExtractionError(f"No se pudo leer la planilla: {exc}") from exc

    combined = "\n\n".join(sections)
    if not combined.strip():
        raise ExtractionError("La planilla no contiene filas legibles.")

    return ExtractedContent(
        text="",
        tables_text=combined,
        images=[],
        page_count=sheets,
        is_scanned=False,
    )
