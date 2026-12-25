import XCTest
import CoreFoundation
@testable import MedDRACore

final class ListingParserTests: XCTestCase {
    func testCSVChineseFallbackBOMQuotedLinesAndManualMapping() throws {
        let csv = "\u{feff}不良事件名称,疾病名称,STUDYID,SITEID,USUBJID,VISIT,AESPID,姓名,PHONE,自选溯源\r\n\"Nausea\nwith \"\"quotes\"\"\",Vomiting,P1,S01,U01,V1,AE1,张三,13812345678,自选值\r\nNausea,,P1,S01,U02,V2,AE2,李四,13912345678,另一值\r\n"
        let document = try ListingParser.parse(data: Data(csv.utf8), filename: "plain.csv")
        XCTAssertEqual(document.summaries[0].headerRows, [1])
        XCTAssertEqual(document.suggestedColumns.map(\.codingType), [.ae, .mh])
        let result = try ListingParser.extract(document)
        XCTAssertEqual(result.occurrenceCount, 3)
        XCTAssertEqual(result.terms.first?.rawTerm, "Nausea\nwith \"quotes\"")
        XCTAssertEqual(result.terms.first?.occurrences.first?.row, 2)
        XCTAssertEqual(result.terms.last?.occurrences.first?.row, 3)
        let provenance = result.terms.flatMap(\.occurrences).flatMap(\.metadata)
        XCTAssertEqual(Set(provenance.map(\.name)), ["STUDYID", "SITEID", "USUBJID", "VISIT", "AESPID"])
        XCTAssertFalse(String(describing: document.sheets).contains("张三"))
        XCTAssertFalse(String(describing: document.sheets).contains("13812345678"))
        let selected = [ColumnOverride(sheetName: "Sheet1", columnIndex: 1, codingType: .other)]
        let mapped = try ListingParser.extract(document, columnOverrides: selected, selectedMetaColumns: [ColumnReference(sheetName: "Sheet1", columnIndex: 9)])
        XCTAssertEqual(mapped.terms.count, 1); XCTAssertEqual(mapped.terms[0].codingType, .other)
        XCTAssertEqual(mapped.terms[0].occurrences[0].metadata[0].value, "自选值")
        XCTAssertTrue(try ListingParser.extract(document, columnOverrides: [], selectedMetaColumns: []).terms.isEmpty)
        XCTAssertThrowsError(try ListingParser.extract(document, selectedMetaColumns: [ColumnReference(sheetName: "Sheet1", columnIndex: 7)]))
        XCTAssertThrowsError(try ListingParser.extract(document, columnOverrides: [ColumnOverride(sheetName: "Sheet1", columnIndex: 8, codingType: .other)]))
    }
    func testGB18030TSVAndDoubleHeader() throws {
        let csv = "不良事件名称,受试者编号,姓名\nAETERM,USUBJID,PATNAME\n头痛,001,张三\n"
        let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let data = try XCTUnwrap(csv.data(using: encoding))
        let doc = try ListingParser.parse(data: data, filename: "普通导出.csv")
        XCTAssertEqual(doc.summaries[0].headerRows, [1, 2])
        XCTAssertEqual(doc.summaries[0].columns[0].oid, "AETERM")
        let terms = try ListingParser.extract(doc).terms
        XCTAssertEqual(terms[0].rawTerm, "头痛"); XCTAssertEqual(terms[0].occurrences[0].row, 3)
        XCTAssertEqual(terms[0].occurrences[0].metadata[0].value, "001")
        let tsv = try ListingParser.parse(data: Data("过敏史\t中心编号\n皮疹\t01\n".utf8), filename: "data.tsv")
        XCTAssertEqual(try ListingParser.extract(tsv).terms[0].codingType, .alr)
        XCTAssertThrowsError(try ListingParser.parse(data: Data("AETERM\n\"not closed".utf8), filename: "bad.csv"))
    }
    func testWorkbookSharedInlineSparseCellsAndMultipleSheets() throws {
        let shared = "<sst xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><si><t>不良事件名称</t></si><si><r><t>Nau</t></r><r><t>sea</t></r></si><si><t>姓名</t></si><si><t>张三</t></si></sst>"
        let header = "<row r=\"1\"><c r=\"A1\" t=\"s\"><v>0</v></c>" + XLSXFixture.inline("C1", "STUDYID") + "<c r=\"D1\" t=\"s\"><v>2</v></c>" + XLSXFixture.inline("AA1", "既往病史") + XLSXFixture.inline("AB1", "标记") + "</row>"
        let body = "<row r=\"2\"><c r=\"A2\" t=\"s\"><v>1</v></c><c r=\"C2\"><v>123</v></c><c r=\"D2\" t=\"s\"><v>3</v></c>" + XLSXFixture.inline("AA2", "Vomiting") + "<c r=\"AB2\" t=\"b\"><v>1</v></c></row>"
        let doubleHeader = "<row r=\"1\">" + XLSXFixture.inline("A1", "不良事件") + XLSXFixture.inline("B1", "受试者编号") + "</row><row r=\"2\">" + XLSXFixture.inline("A2", "AETERM") + XLSXFixture.inline("B2", "USUBJID") + "</row><row r=\"3\">" + XLSXFixture.inline("A3", "头痛") + XLSXFixture.inline("B3", "U02") + "</row>"
        let data = try XLSXFixture.zip(XLSXFixture.files(sheets: [("Sheet1", XLSXFixture.sheet(header + body)), ("导出结果", XLSXFixture.sheet(doubleHeader))], shared: shared), deflated: true)
        let doc = try XLSXParser.parse(data: data)
        XCTAssertEqual(doc.summaries.count, 2); XCTAssertEqual(doc.summaries[0].columns.count, 28)
        XCTAssertEqual(doc.summaries[1].headerRows, [1, 2])
        let extraction = try ListingParser.extract(doc)
        XCTAssertEqual(extraction.terms.map(\.rawTerm), ["Nausea", "Vomiting", "头痛"])
        XCTAssertEqual(extraction.terms[1].occurrences[0].column, 26)
        XCTAssertEqual(extraction.terms[2].occurrences[0].row, 3)
        XCTAssertEqual(doc.sheets[0].rows[0].cells[27], "TRUE")
        XCTAssertNil(doc.sheets[0].rows[0].cells[3])
        XCTAssertEqual(extraction.terms[0].occurrences[0].metadata[0].value, "123")
    }
    func testZIP64DescriptorsStoreDeflateAndCRC() throws {
        let sheet = XLSXFixture.sheet("<row r=\"1\">" + XLSXFixture.inline("A1", "AETERM") + "</row><row r=\"2\">" + XLSXFixture.inline("A2", "Nausea") + "</row>")
        let files = XLSXFixture.files(sheets: [("Sheet1", sheet)])
        for deflated in [false, true] {
            for zip64 in [false, true] {
                let data = try XLSXFixture.zip(files, deflated: deflated, descriptor: true, zip64: zip64)
                XCTAssertEqual(try ListingParser.extract(XLSXParser.parse(data: data, filename: "listing.xlsm")).terms[0].rawTerm, "Nausea")
            }
        }
        XCTAssertThrowsError(try XLSXParser.parse(data: XLSXFixture.zip(files, deflated: true, badCRC: true)))
        var truncated = try XLSXFixture.zip(files); truncated.removeLast()
        XCTAssertThrowsError(try XLSXParser.parse(data: truncated))
    }
    func testRejectXMLInjectionTraversalAndExternalRelationships() throws {
        let ordinary = XLSXFixture.sheet("<row r=\"1\">" + XLSXFixture.inline("A1", "AETERM") + "</row>")
        let malicious = String(repeating: " ", count: 8190) + "<!DOCTYPE worksheet [<!ENTITY steal SYSTEM \"file:///etc/passwd\">]><worksheet><sheetData><row r=\"1\"><c r=\"A1\" t=\"inlineStr\"><is><t>&steal;</t></is></c></row></sheetData></worksheet>"
        XCTAssertThrowsError(try XLSXParser.parse(data: XLSXFixture.zip(XLSXFixture.files(sheets: [("Sheet1", malicious)]), deflated: true)))
        var files = XLSXFixture.files(sheets: [("Sheet1", ordinary)])
        files.append(("../evil.xml", Data("evil".utf8)))
        XCTAssertThrowsError(try XLSXParser.parse(data: XLSXFixture.zip(files)))
        files = XLSXFixture.files(sheets: [("Sheet1", ordinary)], target: "../../../outside.xml")
        XCTAssertThrowsError(try XLSXParser.parse(data: XLSXFixture.zip(files)))
        files = XLSXFixture.files(sheets: [("Sheet1", ordinary)], target: "https://example.invalid/sheet.xml", external: true)
        XCTAssertThrowsError(try XLSXParser.parse(data: XLSXFixture.zip(files)))
        files = XLSXFixture.files(sheets: [("Sheet1", ordinary)])
        let utf16 = "<?xml version=\"1.0\" encoding=\"UTF-16\"?><!DOCTYPE worksheet><worksheet/>"
        files[files.count - 1].1 = Data([0xff, 0xfe]) + utf16.data(using: .utf16LittleEndian)!
        XCTAssertThrowsError(try XLSXParser.parse(data: XLSXFixture.zip(files)))
    }
    func testHeaderPrivacyCoverageAndZIPNames() throws {
        for name in ["NAME", "PATNAME", "INITIALS", "IDCARD", "PHONE", "MOBILE", "EMAIL", "ADDRESS", "患者姓名", "身份证号码", "手机号", "家庭住址", "邮箱"] {
            let doc = try ListingParser.parse(data: Data(("AETERM," + name + "\nNausea,PRIVATE_VALUE\n").utf8), filename: "listing.csv")
            XCTAssertTrue(doc.summaries[0].columns[1].isSensitive, name)
            XCTAssertNil(doc.sheets[0].rows[0].cells[1], name)
            XCTAssertFalse(try ListingParser.extract(doc).terms[0].occurrences[0].metadata.contains { $0.value == "PRIVATE_VALUE" })
        }
        for header in ["不良事件名称", "不良事件", "AE名称", "既往病史", "疾病名称", "伴随疾病", "过敏史", "手术/操作名称"] {
            let doc = try ListingParser.parse(data: Data((header + "\nNausea\n").utf8), filename: "listing.csv")
            XCTAssertEqual(try ListingParser.extract(doc).terms.count, 1, header)
        }
        XCTAssertFalse(ListingParser.isSensitiveHeader("不良事件名称 (AENAME)"))
        XCTAssertTrue(ListingParser.isSensitiveHeader("患者姓名 (AENAME)"))
        XCTAssertEqual(try ListingZIP.decodeName(Data([0x82]), flags: 0), "é")
        XCTAssertThrowsError(try ListingZIP.decodeName(Data([0x82]), flags: 0x800))
        for path in ["/absolute", "C:/drive", "a/../outside", "a\\outside", "a//b"] { XCTAssertThrowsError(try ListingZIP.validateName(path)) }
        let sheet = XLSXFixture.sheet("<row r=\"1\">" + XLSXFixture.inline("A1", "AETERM") + "</row>")
        let repeated = XLSXFixture.files(sheets: [("One", sheet), ("Two", sheet)], target: "worksheets/sheet1.xml")
        XCTAssertThrowsError(try XLSXParser.parse(data: XLSXFixture.zip(repeated)))
    }
    func testLimits() throws {
        let csv = Data("AETERM\nNausea\nVomiting\n".utf8)
        XCTAssertThrowsError(try ListingParser.parse(data: csv, filename: "data.csv", limits: ImportLimits(maxRowsPerSheet: 2)))
        let unique = try ListingParser.parse(data: csv, filename: "data.csv", limits: ImportLimits(maxUniqueTerms: 1))
        XCTAssertThrowsError(try ListingParser.extract(unique))
        let occurrence = try ListingParser.parse(data: Data("AETERM\nNausea\nNausea\n".utf8), filename: "data.csv", limits: ImportLimits(maxOccurrences: 1))
        XCTAssertThrowsError(try ListingParser.extract(occurrence))
        let fortyOne = (0..<257).map { ("Sheet\($0)", XLSXFixture.sheet("")) }
        XCTAssertThrowsError(try XLSXParser.parse(data: XLSXFixture.zip(XLSXFixture.files(sheets: fortyOne), deflated: true)))
        let bomb = try XLSXFixture.zip([("large.xml", Data(repeating: 65, count: 100_000))], deflated: true)
        XCTAssertThrowsError(try XLSXParser.parse(data: bomb, limits: ImportLimits(maxUncompressedBytes: 10_000)))
    }
}
