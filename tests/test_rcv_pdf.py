from __future__ import annotations

from io import BytesIO

from reportlab.lib import colors
from reportlab.lib.pagesizes import A4
from reportlab.platypus import SimpleDocTemplate, Table, TableStyle

from src.parsers.extractors import tabular
from src.services.leak_audit_service import compute_folio_gaps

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
