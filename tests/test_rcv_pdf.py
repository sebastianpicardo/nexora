from __future__ import annotations

from io import BytesIO
from pathlib import Path

from reportlab.lib import colors
from reportlab.lib.pagesizes import A4
from reportlab.platypus import SimpleDocTemplate, Table, TableStyle

from src.parsers.extractors import tabular
from src.services.leak_audit_service import _looks_like_single_purchase_document, compute_folio_gaps

ROOT = Path(__file__).resolve().parent.parent
SAMPLE_RCV_PDF = ROOT / "samples" / "Cotizacion_Ferreteria_15_Folios_RCV.pdf"
SAMPLE_QUOTE_CSV = ROOT / "samples" / "Cotizacion_Ferreteria_20_Items_Nexora.csv"

RCV_HEADER = [
    "Tipo DTE",
    "Folio",
    "RUT Proveedor",
    "Razón Social",
    "Fecha",
    "Neto",
    "IVA",
    "Total",
]

RCV_ROWS = [
    ["33", "1001", "76.111.222-3", "Ferretería Los Andes", "2026-01-05", "100000", "19000", "119000"],
    ["33", "1002", "76.111.222-3", "Ferretería Los Andes", "2026-01-06", "50000", "9500", "59500"],
    ["33", "1004", "76.111.222-3", "Ferretería Los Andes", "2026-01-08", "20000", "3800", "23800"],
    ["33", "1005", "76.111.222-3", "Ferretería Los Andes", "2026-01-09", "30000", "5700", "35700"],
]


def _csv(rows: list[list[str]]) -> bytes:
    return ("\n".join(";".join(row) for row in rows) + "\n").encode("utf-8")


def _pdf_table(rows: list[list[str]]) -> bytes:
    buffer = BytesIO()
    document = SimpleDocTemplate(buffer, pagesize=A4)
    table = Table(rows, repeatRows=1)
    table.setStyle(
        TableStyle(
            [
                ("GRID", (0, 0), (-1, -1), 0.5, colors.black),
                ("BACKGROUND", (0, 0), (-1, 0), colors.lightgrey),
            ]
        )
    )
    document.build([table])
    return buffer.getvalue()


def test_rcv_document_csv_is_detected():
    content = _csv([RCV_HEADER, *RCV_ROWS])

    result = tabular.extract_tabular_document(content, "rcv_compras.csv")

    assert result is not None
    document, metadata = result
    assert metadata["rcv_type"] == "document"
    assert len(metadata["document_rows"]) == 4
    assert metadata["document_rows"][0]["folio"] == "1001"
    assert document.items == []


def test_rcv_document_pdf_tabular_is_detected():
    content = _pdf_table([RCV_HEADER, *RCV_ROWS])

    result = tabular.extract_tabular_document(content, "rcv_compras.pdf")

    assert result is not None
    _, metadata = result
    assert metadata["rcv_type"] == "document"
    folios = [row["folio"] for row in metadata["document_rows"]]
    assert folios == ["1001", "1002", "1004", "1005"]


def test_compute_folio_gaps_detects_missing_range():
    rows = [{"folio": row[1], "tipo_doc": row[0]} for row in RCV_ROWS]

    gaps = compute_folio_gaps(rows)

    assert gaps["missing_folios"] == 1
    assert gaps["count"] == 1
    assert gaps["ranges"][0] == {"tipo_doc": "33", "from": 1003, "to": 1003, "missing": 1}


def test_compute_folio_gaps_without_gaps():
    rows = [
        {"folio": "1001", "tipo_doc": "33"},
        {"folio": "1002", "tipo_doc": "33"},
    ]

    gaps = compute_folio_gaps(rows)

    assert gaps["missing_folios"] == 0
    assert gaps["ranges"] == []


def test_detect_rcv_type_flags_multi_folio_and_ignores_single_invoice():
    from src.api.routes.documents import _detect_rcv_type

    multi = _csv([RCV_HEADER, *RCV_ROWS])
    assert _detect_rcv_type(multi, "rcv.csv") == "document"

    single = _csv([RCV_HEADER, RCV_ROWS[0]])
    assert _detect_rcv_type(single, "factura.csv") is None

RCV_UNIT_HEADER = [
    "Tipo DTE",
    "Folio",
    "RUT Proveedor",
    "Razón Social",
    "Fecha",
    "Neto (CLP)",
    "IVA 19%",
    "Total (CLP)",
]


def test_rcv_pdf_with_units_and_note_rows_is_detected():
    note_row = ["", "", "", "Nota: folio 1003 no informado por el SII", "", "", "", ""]
    content = _pdf_table([RCV_UNIT_HEADER, RCV_ROWS[0], note_row, *RCV_ROWS[1:]])

    result = tabular.extract_tabular_document(content, "rcv_compras.pdf")

    assert result is not None
    _, metadata = result
    assert metadata["rcv_type"] == "document"
    assert [row["folio"] for row in metadata["document_rows"]] == ["1001", "1002", "1004", "1005"]
    assert metadata["skipped_rows"] == 1
    assert metadata["warnings"]


def test_sample_rcv_pdf_with_note_rows_is_detected_and_skips_notes():
    content = SAMPLE_RCV_PDF.read_bytes()

    result = tabular.extract_tabular_document(content, SAMPLE_RCV_PDF.name)

    assert result is not None
    _, metadata = result
    folios = [row["folio"] for row in metadata["document_rows"]]
    assert metadata["rcv_type"] == "document"
    assert len(folios) == 14
    assert "8" not in folios
    assert metadata["processed_rows"] == 14
    assert metadata["skipped_rows"] == 2
    assert compute_folio_gaps(metadata["document_rows"])["missing_folios"] == 1

    from src.api.routes.documents import _detect_rcv_type

    assert _detect_rcv_type(content, SAMPLE_RCV_PDF.name) == "document"
    assert _detect_rcv_type(SAMPLE_QUOTE_CSV.read_bytes(), SAMPLE_QUOTE_CSV.name) is None


def test_single_purchase_document_is_not_treated_as_rcv_items():
    quote_metadata = {"rcv_type": "item", "header_fields": ["description", "unit_price"]}
    rcv_metadata = {
        "rcv_type": "item",
        "header_fields": ["description", "unit_price", "folio", "tipo_doc", "rut"],
    }

    assert _looks_like_single_purchase_document(quote_metadata, "Cotizacion_Ferreteria.csv")
    assert not _looks_like_single_purchase_document(quote_metadata, "rcv_items.xlsx")
    assert not _looks_like_single_purchase_document(rcv_metadata, "cotizacion_factura.pdf")
