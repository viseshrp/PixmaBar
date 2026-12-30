import Foundation
import CoreGraphics
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Testing
@testable import PixmaCore

@Suite("IPP Codec & MX490 Safety Guards")
struct IPPCodecTests {
    @Test("Round-trip IPP request builder & response parser with nested media-col")
    func testIPPBuilderAndParser() throws {
        var builder = IPPRequestBuilder(operation: .validateJob, requestID: 42)
        builder.beginGroup(.operationAttributes)
        builder.addString(.charset, name: "attributes-charset", value: "utf-8")
        builder.addString(.naturalLanguage, name: "attributes-natural-language", value: "en")
        builder.addString(.uri, name: "printer-uri", value: "ipp://192.0.2.50:631/ipp/print")
        builder.addString(.mimeMediaType, name: "document-format", value: "image/urf")
        builder.beginGroup(.jobAttributes)
        builder.addInteger("copies", value: 2)
        builder.addMediaCol(xDimension: 21590, yDimension: 27940, leftMargin: 640, rightMargin: 630, topMargin: 500, bottomMargin: 500)
        let bytes = builder.finish()

        // Replace operation code (0x0004) with status code (0x0000) to parse via IPPParser
        var responseBytes = bytes
        responseBytes[2] = 0x00
        responseBytes[3] = 0x00

        let parsed = try IPPParser.parse(responseBytes)
        #expect(parsed.versionMajor == 2)
        #expect(parsed.versionMinor == 0)
        #expect(parsed.statusCode == 0x0000)
        #expect(parsed.isSuccess)
        #expect(parsed.requestID == 42)
        #expect(parsed.operationGroup?.firstString("document-format") == "image/urf")
        #expect(parsed.jobGroups.first?.firstInt("copies") == 2)

        if case .collection(let mc) = parsed.jobGroups.first?.attributes["media-col"]?.first {
            #expect(mc["media-left-margin"]?.first?.intValue == 640)
            #expect(mc["media-right-margin"]?.first?.intValue == 630)
            if case .collection(let sz) = mc["media-size"]?.first {
                #expect(sz["x-dimension"]?.first?.intValue == 21590)
                #expect(sz["y-dimension"]?.first?.intValue == 27940)
            } else {
                Issue.record("Missing nested media-size collection")
            }
        } else {
            Issue.record("Missing media-col collection")
        }
    }

    @Test("MX490 firmware hang guards reject application/pdf, image/png, and copies >= 100")
    func testMX490SafetyGuards() {
        let client = IPPClient()
        let okSettings = PrintJobSettings()

        #expect(throws: IPPCodecError.self) {
            try client.enforceMX490SafetyGuards(settings: okSettings, documentFormat: "application/pdf")
        }
        #expect(throws: IPPCodecError.self) {
            try client.enforceMX490SafetyGuards(settings: okSettings, documentFormat: "image/png")
        }

        var badCopies = PrintJobSettings()
        badCopies.copies = 100
        #expect(throws: IPPCodecError.self) {
            try client.enforceMX490SafetyGuards(settings: badCopies, documentFormat: "image/urf")
        }

        #expect(throws: Never.self) {
            try client.enforceMX490SafetyGuards(settings: okSettings, documentFormat: "image/urf")
            try client.enforceMX490SafetyGuards(settings: okSettings, documentFormat: "image/jpeg")
        }
    }
}

@Suite("Apple Raster (UNIRAST / image/urf) Bit-Exact Verification")
struct URFRasterEncoderTests {
    @Test("RGB24 UNIRAST header matches Apple rastertourf (duplex=0x01) and inverted PackBits round-trips losslessly")
    func testRGB24RoundTripAndHeader() throws {
        let width = 8
        let height = 5
        // Row 0: 4 distinct pixels (Red, Green, Blue, Yellow) + 4 white pixels (exercises literal + EOL white!)
        let row0: [UInt8] = [
            0xFF, 0x00, 0x00,  0x00, 0xFF, 0x00,  0x00, 0x00, 0xFF,  0xFF, 0xFF, 0x00,
            0xFF, 0xFF, 0xFF,  0xFF, 0xFF, 0xFF,  0xFF, 0xFF, 0xFF,  0xFF, 0xFF, 0xFF,
        ]
        // Row 1 & 2: identical solid dark gray (exercises vertical line repeat + horizontal RLE repeat!)
        let rowGray = Array(repeating: [UInt8]([0x22, 0x33, 0x44]), count: width).flatMap { $0 }
        // Row 3 & 4: pure white rows (exercises vertical repeat + 0x80 white line!)
        let rowWhite = [UInt8](repeating: 0xFF, count: width * 3)

        var rawPixels = Data()
        rawPixels.append(contentsOf: row0)
        rawPixels.append(contentsOf: rowGray)
        rawPixels.append(contentsOf: rowGray)
        rawPixels.append(contentsOf: rowWhite)
        rawPixels.append(contentsOf: rowWhite)

        let encoded = try URFRasterEncoder.encode(pages: [
            .init(width: width, height: height, dpi: 600, isGrayscale: false, qualityByte: 4, pixels: rawPixels)
        ])

        // Verify exact Apple UNIRAST file & page header bytes
        #expect(encoded.prefix(8) == URFRasterEncoder.magic)
        #expect(encoded[12] == 24)    // bpp = 24
        #expect(encoded[13] == 1)     // sRGB
        #expect(encoded[14] == 1)     // duplex = 1 (No Duplex, verified against Apple rastertourf!)
        #expect(encoded[15] == 4)     // quality = Normal (4)

        // Verify inverted PackBits literal code for Row 0:
        // byte 44 = lineRepeatMinus1 (0), byte 45 = 257 - 4 = 253 (0xFD) for 4 distinct RGB pixels!
        #expect(encoded[44] == 0x00)
        #expect(encoded[45] == 0xFD)

        // Full decode round-trip must reproduce every single pixel byte identically
        let decoded = try URFRasterEncoder.decode(encoded)
        #expect(decoded.count == 1)
        #expect(decoded[0].width == width)
        #expect(decoded[0].height == height)
        #expect(decoded[0].dpi == 600)
        #expect(decoded[0].duplex == 1)
        #expect(decoded[0].pixels == rawPixels)
    }

    @Test("Gray8 (W8) UNIRAST round-trips losslessly")
    func testGray8RoundTrip() throws {
        let width = 16
        let height = 4
        var raw = Data()
        for y in 0..<height {
            for x in 0..<width {
                raw.append(UInt8((x * 13 + y * 31) % 256))
            }
        }
        let encoded = try URFRasterEncoder.encode(pages: [
            .init(width: width, height: height, dpi: 600, isGrayscale: true, qualityByte: 5, pixels: raw)
        ])
        #expect(encoded[12] == 8)   // bpp = 8
        #expect(encoded[13] == 0)   // sGray (W8)
        #expect(encoded[14] == 1)   // duplex = 1
        let decoded = try URFRasterEncoder.decode(encoded)
        #expect(decoded[0].pixels == raw)
    }

    @Test("DocumentRasterizer converts a PDF into valid 600 DPI UNIRAST (image/urf) payload")
    func testPDFToURFRasterizer() throws {
        let tmpPDF = FileManager.default.temporaryDirectory.appendingPathComponent("pixmabar_test_\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tmpPDF) }
        let pdfBytes = """
        %PDF-1.4
        1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
        2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj
        3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 288 432] /Contents 4 0 R >> endobj
        4 0 obj << /Length 33 >> stream
        0.1 0.5 0.9 rg 20 20 80 80 re f
        endstream endobj
        xref
        0 5
        0000000000 65535 f 
        0000000009 00000 n 
        0000000058 00000 n 
        0000000115 00000 n 
        0000000198 00000 n 
        trailer << /Size 5 /Root 1 0 R >>
        startxref
        281
        %%EOF
        """
        try Data(pdfBytes.utf8).write(to: tmpPDF)

        var settings = PrintJobSettings()
        settings.mediaSize = .photo4x6
        settings.borderless = true
        settings.colorMode = .color
        settings.quality = .normal

        let payload = try DocumentRasterizer.buildPrintPayload(source: .pdf(tmpPDF), settings: settings)
        #expect(payload.mimeType == "image/urf")
        #expect(payload.pageCount == 1)
        #expect(payload.pixelWidth == 2400)
        #expect(payload.pixelHeight == 3600)
        #expect(payload.data.prefix(8) == URFRasterEncoder.magic)

        let decoded = try URFRasterEncoder.decode(payload.data)
        #expect(decoded.count == 1)
        #expect(decoded[0].width == 2400)
        #expect(decoded[0].height == 3600)
        #expect(decoded[0].duplex == 1)

        // Verify Retina-crisp default preview height (2400px) and zoom upgrade (3600px)
        let defaultPreview = try DocumentRasterizer.renderPreviewImage(source: .pdf(tmpPDF), pageIndex: 0, settings: settings)
        #expect(defaultPreview.height == 2400)
        let zoomedPreview = try DocumentRasterizer.renderPreviewImage(source: .pdf(tmpPDF), pageIndex: 0, settings: settings, previewMaxPixelHeight: 3600)
        #expect(zoomedPreview.height == 3600)
    }
}

@Suite("Canon BJNP & WSD Parsers (Real Captured MX490 Payloads)")
struct BJNPAndWSDParserTests {
    @Test("BJNP 0x20 packet with non-UTF8 0x81 header parses CL-246 / PG-245 BSCCe telemetry")
    func testBJNPStatusParsing() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8" ?>
        <cmd xmlns:ivec="http://www.canon.com/ns/cmd/2008/07/common/" xmlns:cijn="http://www.canon.com/ns/wdp/2008/01/print/">
          <ivec:contents>
            <ivec:operation>GetStatusResponse</ivec:operation>
            <ivec:param_set servicetype="print">
              <ivec:response>OK</ivec:response>
              <ivec:status>idle</ivec:status>
              <ivec:status_detail>MarkerSupplyAttention</ivec:status_detail>
              <cijn:IJPrinterStatus>
                <cijn:Name>BSCCe</cijn:Name>
                <cijn:ReadData><![CDATA[BST:04;CHD:CL,BK;CTK:CL,LLOW,/,BK,SET;CIR:CL=000,BK=060;DJS:NO;DBS:NO;DWS:1499;DOC:4,00,NO;TCA:CL,AC,/,BK,AC;TNI:CL,CL-246<Color>,/,BK,PG-245<Black>;]]></cijn:ReadData>
              </cijn:IJPrinterStatus>
              <ivec:current_support_code/>
              <ivec:currentpapertype physicalinputbin="inputbin_p1"/>
            </ivec:param_set>
          </ivec:contents>
        </cmd>
        """
        // Construct actual 16-byte BJNP response header with byte 4 = 0x81 (non-UTF8!)
        var pkt = BJNPClient.buildHeader(deviceType: 0x81, command: 0x20, sequence: 0, sessionID: 0, payloadLength: UInt32(xml.utf8.count))
        pkt.append(Data(xml.utf8))

        let snap = try BJNPClient.parseGetStatusPacket(pkt)
        #expect(snap.status == "idle")
        #expect(snap.warningCode == "1499")
        #expect(snap.isCoverOpen == false)
        #expect(snap.inputBin == "inputbin_p1")
        #expect(snap.cartridges.count == 2)

        let cl = snap.cartridges.first(where: { $0.slotCode == "CL" })
        let bk = snap.cartridges.first(where: { $0.slotCode == "BK" })
        #expect(cl?.modelPartNumber == "CL-246")
        #expect(cl?.levelPercent == 0)
        #expect(cl?.health == .veryLow)
        #expect(bk?.modelPartNumber == "PG-245")
        #expect(bk?.levelPercent == 60)
        #expect(bk?.health == .ok)
        #expect(bk?.effectiveHealth == .ok)
        #expect(snap.operatorCallCode == nil)
        #expect(snap.activeSupportCode == nil)
    }

    @Test("BJNP reconciles 10% Black CTK:SET to Low and parses DOC:4,00,1003 as Out of Paper instead of Cover Open")
    func testBJNP10PercentHealthAndDOCSupportCodes() throws {
        // Real captured MX490 payload during out-of-paper (1003) with PG-245 at 10% (CTK still reports SET)
        let xml1003 = """
        <?xml version="1.0" encoding="utf-8" ?>
        <cmd xmlns:ivec="http://www.canon.com/ns/cmd/2008/07/common/" xmlns:cijn="http://www.canon.com/ns/wdp/2008/01/print/">
          <ivec:contents>
            <ivec:operation>GetStatusResponse</ivec:operation>
            <ivec:param_set servicetype="print">
              <ivec:response>OK</ivec:response>
              <ivec:status>notready</ivec:status>
              <ivec:status_detail>DeviceBusy</ivec:status_detail>
              <cijn:IJPrinterStatus>
                <cijn:Name>BSCCe</cijn:Name>
                <cijn:ReadData><![CDATA[BST:2C;CTK:CL,LLOW,/,BK,SET;CIR:CL=000,BK=010;DJS:NO;DBS:DS;DWS:1499;DOC:4,00,1003;TCA:CL,AC,/,BK,AC;TNI:CL,CL-246<Color>,/,BK,PG-245<Black>;]]></cijn:ReadData>
              </cijn:IJPrinterStatus>
              <ivec:current_support_code>1003</ivec:current_support_code>
            </ivec:param_set>
          </ivec:contents>
        </cmd>
        """
        let snap1003 = BJNPClient.parseStatusXML(xml1003)
        #expect(snap1003.operatorCallCode == "1003")
        #expect(snap1003.activeSupportCode == "1003")
        #expect(snap1003.isCoverOpen == false)
        #expect(snap1003.coverState == "Closed")

        let bk = snap1003.cartridges.first(where: { $0.slotCode == "BK" })
        #expect(bk?.levelPercent == 10)
        #expect(bk?.health == .low)
        #expect(bk?.effectiveHealth == .low)
        #expect(bk?.effectiveHealth.displayLabel == "Low")
        #expect(bk?.isLow == true)
        #expect(bk?.isCriticallyLow == false)

        let cl = snap1003.cartridges.first(where: { $0.slotCode == "CL" })
        #expect(cl?.levelPercent == 0)
        #expect(cl?.effectiveHealth == .veryLow)
        #expect(cl?.isCriticallyLow == true)

        // Real cover-open code (1200) sets isCoverOpen == true
        let xml1200 = """
        <cmd xmlns:ivec="http://www.canon.com/ns/cmd/2008/07/common/" xmlns:cijn="http://www.canon.com/ns/wdp/2008/01/print/">
          <ivec:contents><ivec:param_set servicetype="print">
            <ivec:status>notready</ivec:status>
            <cijn:IJPrinterStatus><cijn:ReadData><![CDATA[DOC:4,00,1200;CIR:CL=000,BK=000;CTK:CL,LLOW,/,BK,SET;]]></cijn:ReadData></cijn:IJPrinterStatus>
            <ivec:current_support_code>1200</ivec:current_support_code>
          </ivec:param_set></ivec:contents>
        </cmd>
        """
        let snap1200 = BJNPClient.parseStatusXML(xml1200)
        #expect(snap1200.isCoverOpen == true)
        #expect(snap1200.coverState == "Open")
        #expect(snap1200.activeSupportCode == "1200")
        let bkEmpty = snap1200.cartridges.first(where: { $0.slotCode == "BK" })
        #expect(bkEmpty?.effectiveHealth == .veryLow)
        #expect(bkEmpty?.isCriticallyLow == true)

        // Support code classifications & PrintJobRecord aborted status helpers
        #expect(CanonSupportCodeInfo.describe("1003").category == .paperEmpty)
        #expect(CanonSupportCodeInfo.describe("1200").category == .coverOpen)
        #expect(CanonSupportCodeInfo.describe("1300").category == .paperJam)
        #expect(CanonSupportCodeInfo.describe("1688").category == .inkEmpty)
        #expect(CanonSupportCodeInfo.describe("1499").category == .inkLow)
        #expect(CanonSupportCodeInfo.describe("1401").category == .cartridgeError)
        #expect(CanonSupportCodeInfo.describe("2110").category == .paperMismatch)
        #expect(CanonSupportCodeInfo.describe("5100").category == .hardwareError)

        let abortedJob = PrintJobRecord(
            id: 3,
            uri: "ipp://192.168.68.73/jobs?3",
            name: "Doc.pdf",
            userName: "visesh",
            stateCode: 8,
            stateReasons: ["aborted-by-system"],
            impressions: 2,
            impressionsCompleted: 1
        )
        #expect(abortedJob.isAborted == true)
        #expect(abortedJob.isCompletedSuccessfully == false)
        #expect(abortedJob.failureReasonSummary == "aborted-by-system")

        let okJob = PrintJobRecord(
            id: 2,
            uri: "ipp://192.168.68.73/jobs?2",
            name: "Doc2.pdf",
            userName: "visesh",
            stateCode: 9,
            stateReasons: ["job-completed-successfully"],
            impressions: 2,
            impressionsCompleted: 2
        )
        #expect(okJob.isCompletedSuccessfully == true)
        #expect(okJob.isAborted == false)
        #expect(okJob.failureReasonSummary == nil)
    }

    @Test("WSD MTOM multipart/related extracts binary JPEG cleanly & detects ADF exhaustion fault")
    func testWSDMTOMAndFaults() throws {
        let fakeJPEG = Data([0xFF, 0xD8, 0xFF, 0xE1, 0x00, 0x10, 0x45, 0x78, 0x69, 0x66, 0xFF, 0xD9])
        let boundary = "canon-mtom-boundary-123"
        var mtom = Data()
        mtom.append(Data("--\(boundary)\r\nContent-Type: application/xop+xml;charset=UTF-8\r\n\r\n<soap:Envelope><xop:Include href=\"cid:img1\"/></soap:Envelope>\r\n".utf8))
        mtom.append(Data("--\(boundary)\r\nContent-Type: image/jpeg\r\nContent-Transfer-Encoding: binary\r\nContent-ID: <img1>\r\n\r\n".utf8))
        mtom.append(fakeJPEG)
        mtom.append(Data("\r\n--\(boundary)--\r\n".utf8))

        let extracted = try WSDClient.extractBinaryFromMTOM(
            data: mtom,
            contentTypeHeader: "multipart/related; type=\"application/xop+xml\"; boundary=\"\(boundary)\""
        )
        #expect(extracted == fakeJPEG)

        let faultXML = """
        <soap:Envelope><soap:Body><soap:Fault>
          <soap:Code><soap:Subcode><soap:Value>wscn:ClientErrorNoImagesAvailable</soap:Value></soap:Subcode></soap:Code>
          <soap:Reason><soap:Text xml:lang="en">No images available</soap:Text></soap:Reason>
        </soap:Fault></soap:Body></soap:Envelope>
        """
        #expect(throws: WSDError.self) {
            try WSDClient.throwIfFault(faultXML)
        }

        // Verify Canon KS_HTTP/1.0 InvalidArgs fault surfaces <soap:Detail> (e.g. JobInformation)
        let invalidArgsXML = """
        <soap:Envelope><soap:Body><soap:Fault>
          <soap:Code><soap:Value>soap:Sender</soap:Value><soap:Subcode><soap:Value>wscn:InvalidArgs</soap:Value></soap:Subcode></soap:Code>
          <soap:Reason><soap:Text xml:lang="en">At least one input argument is invalid.</soap:Text></soap:Reason>
          <soap:Detail>JobInformation</soap:Detail>
        </soap:Fault></soap:Body></soap:Envelope>
        """
        do {
            try WSDClient.throwIfFault(invalidArgsXML)
            Issue.record("Expected soapFault to be thrown for InvalidArgs")
        } catch WSDError.soapFault(let code, let reason) {
            #expect(code == "wscn:InvalidArgs")
            #expect(reason.contains("JobInformation"))
        }

        // Verify ServerErrorNotAcceptingJobs maps to dedicated scannerNotAcceptingJobs error
        let busyXML = """
        <soap:Envelope><soap:Body><soap:Fault>
          <soap:Code><soap:Value>soap:Receiver</soap:Value><soap:Subcode><soap:Value>wscn:ServerErrorNotAcceptingJobs</soap:Value></soap:Subcode></soap:Code>
          <soap:Reason><soap:Text xml:lang="en">The service is temporarily blocked and can't accept new job or document requests.</soap:Text></soap:Reason>
          <soap:Detail></soap:Detail>
        </soap:Fault></soap:Body></soap:Envelope>
        """
        do {
            try WSDClient.throwIfFault(busyXML)
            Issue.record("Expected scannerNotAcceptingJobs to be thrown")
        } catch WSDError.scannerNotAcceptingJobs(let reason) {
            #expect(reason.contains("temporarily blocked"))
        }
    }

    @Test("WSD buildScanTicketXML includes required Canon JobInformation element and escapes XML")
    func testWSDScanTicketIncludesJobInformation() {
        var platenSettings = ScanJobSettings()
        platenSettings.source = .platen
        platenSettings.dpi = .dpi300
        platenSettings.regionPreset = .a4
        platenSettings.contentType = .text

        let platenXML = WSDClient.buildScanTicketXML(
            settings: platenSettings,
            capabilities: .mx490Default,
            jobName: "Scan & Save",
            userName: "alice<test>"
        )
        #expect(platenXML.contains("<wscn:JobInformation>PixmaBar WSD Scan</wscn:JobInformation>"))
        #expect(platenXML.contains("<wscn:JobName>Scan &amp; Save</wscn:JobName>"))
        #expect(platenXML.contains("<wscn:JobOriginatingUserName>alice&lt;test&gt;</wscn:JobOriginatingUserName>"))
        #expect(platenXML.contains("<wscn:ImagesToTransfer>1</wscn:ImagesToTransfer>"))
        #expect(platenXML.contains("<wscn:ScanRegionWidth>8268</wscn:ScanRegionWidth>"))
        #expect(platenXML.contains("<wscn:ScanRegionHeight>11680</wscn:ScanRegionHeight>"))

        var adfSettings = ScanJobSettings()
        adfSettings.source = .adf
        adfSettings.scanAllADFPages = true
        let adfXML = WSDClient.buildScanTicketXML(settings: adfSettings, jobName: "ADFJob", userName: "")
        #expect(adfXML.contains("<wscn:JobOriginatingUserName>PixmaBar</wscn:JobOriginatingUserName>"))
        #expect(adfXML.contains("<wscn:JobInformation>PixmaBar WSD Scan</wscn:JobInformation>"))
        #expect(adfXML.contains("<wscn:ImagesToTransfer>0</wscn:ImagesToTransfer>"))
    }

    @Test("ScanJobSettings strictly clamps out-of-bounds dimensions against MX490 silent clamping")
    func testScanRegionClamping() {
        var s = ScanJobSettings()
        s.source = .platen
        s.regionPreset = .custom
        s.xOffsetThousandths = 0
        s.yOffsetThousandths = 0
        s.widthThousandths = 99999
        s.heightThousandths = 99999
        let clamped = s.clampedRegion(using: .mx490Default)
        #expect(clamped.w == 8500)
        #expect(clamped.h == 11680)

        s.source = .adf
        let clampedADF = s.clampedRegion(using: .mx490Default)
        #expect(clampedADF.w == 8500)
        #expect(clampedADF.h == 14000)
    }

    @Test("WS-Eventing push SOAP parser decodes PrinterStatusSummaryEvent and JobStatusEvent")
    func testWSDPushEventParsing() {
        let pushXML = """
        <soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope"
                       xmlns:wsa="http://schemas.xmlsoap.org/ws/2004/08/addressing"
                       xmlns:wprt="http://schemas.microsoft.com/windows/2006/08/wdp/print">
          <soap:Header>
            <wsa:Action>http://schemas.microsoft.com/windows/2006/08/wdp/print/PrinterStatusSummaryEvent</wsa:Action>
          </soap:Header>
          <soap:Body>
            <wprt:PrinterStatusSummaryEvent>
              <wprt:StatusSummary>
                <wprt:PrinterState>Processing</wprt:PrinterState>
                <wprt:PrinterPrimaryStateReason>MarkerSupplyLow</wprt:PrinterPrimaryStateReason>
              </wprt:StatusSummary>
            </wprt:PrinterStatusSummaryEvent>
          </soap:Body>
        </soap:Envelope>
        """
        let ev = WSDEventSubscriber.parsePushSOAPEvent(pushXML)
        #expect(ev.source == "Print")
        #expect(ev.action == "PrinterStatusSummaryEvent")
        #expect(ev.state == "Processing")
        #expect(ev.stateReason == "MarkerSupplyLow")
        #expect(ev.summary.contains("Processing"))
    }
}

@Suite("Canon Remote UI (/rui/*.cgi) Parsers & Validation")
struct RemoteUIClientTests {
    @Test("Parses live MX490 LAN, Utilities, AirPrint, Firmware, Security, TLS, and Cloud XML responses")
    func testRemoteUIXMLParsers() throws {
        let lanXML = """
        <?xml version="1.0" ?><response><CONFIRM_LAN_SETTINGS><CONNECT_TYPE>WIRELESS_IPV4V6</CONNECT_TYPE><MAC_ADD>AA-BB-CC-11-22-33</MAC_ADD><IPV4_ADD>192.0.2.50</IPV4_ADD><IPV4_MASK>255.255.255.0</IPV4_MASK><IPV4_GATEWAY>192.0.2.1</IPV4_GATEWAY><IPV6_ADD>FE80:0000:0000:0000:A8BB:CCFF:FE11:2233</IPV6_ADD><IPV6_LENGTH>64</IPV6_LENGTH><SSID>Home-WiFi-5G</SSID><LAN_SECURITY>WPA2_AES</LAN_SECURITY><SIGNAL_STRENGTH>100</SIGNAL_STRENGTH><LINK_QUALITY>100</LINK_QUALITY><TRANSMISSION>150</TRANSMISSION></CONFIRM_LAN_SETTINGS></response>
        """
        let lan = RemoteUIClient.parseLANSettings(lanXML)
        #expect(lan.ssid == "Home-WiFi-5G")
        #expect(lan.signalStrength == 100)
        #expect(lan.linkSpeedMbps == 150)
        #expect(lan.ipv4Address == "192.0.2.50")

        let utXML = """
        <?xml version="1.0" ?><response><PAGE_UTILITY><SILENT_MODE>ON</SILENT_MODE><ST_TIME_H>21</ST_TIME_H><ST_TIME_M>0</ST_TIME_M><END_TIME_H>7</END_TIME_H><END_TIME_M>0</END_TIME_M><POWER_SAVE_ON>0</POWER_SAVE_ON><POWER_SAVE_OFF>1</POWER_SAVE_OFF><POWER_SAVE_TIME>240</POWER_SAVE_TIME><DRY_LEVEL>3</DRY_LEVEL><PAPER_GAP>0</PAPER_GAP><DETECT_PAPER_WIDTH>1</DETECT_PAPER_WIDTH><DETECT_MEDIAINFO_MISMATCH>0</DETECT_MEDIAINFO_MISMATCH></PAGE_UTILITY><RESULT>RD_PAGE_UT</RESULT></response>
        """
        let ut = RemoteUIClient.parseUtilitiesSettings(utXML)
        #expect(ut.quietMode == .on)
        #expect(ut.autoPowerOffMinutes == .min240)
        #expect(ut.inkDryingWaitLevel == 3)
        #expect(ut.preventPaperAbrasion == false)

        let appXML = """
        <?xml version="1.0" ?><response><PAGE_APP><BONNAME>Canon MX490 series</BONNAME><BONNOTE>Office</BONNOTE><GEOLOC1_NS>1</GEOLOC1_NS><GEOLOC1_TIME>37</GEOLOC1_TIME><GEOLOC2_EW>0</GEOLOC2_EW><GEOLOC2_TIME>122</GEOLOC2_TIME><AAPBATCHSET>1</AAPBATCHSET><DETECT_PAPER_WIDTH>1</DETECT_PAPER_WIDTH></PAGE_APP></response>
        """
        let ap = RemoteUIClient.parseAirPrintSettings(appXML)
        #expect(ap.bonjourName == "Canon MX490 series")
        #expect(ap.locationNote == "Office")
        #expect(ap.airPrintEnabled == true)
        #expect(ap.latDegrees == 37)
        #expect(ap.lonDegrees == 122)

        let tlsXML = """
        <?xml version="1.0" ?><response><PAGE_TLS><VERSION>3</VERSION><NUMBER> 00 AD 41</NUMBER><ISSUER>CN=Canon Inkjet Printer</ISSUER><START_DATE>2014:01:01:00:00:00</START_DATE><END_DATE>2033:12:31:23:59:59</END_DATE><SUBJECT>CN=Canon Inkjet Printer</SUBJECT><KEY_BIT>2048</KEY_BIT><HASH> DD 16 09</HASH></PAGE_TLS></response>
        """
        let sec = RemoteUIClient.parseSecurity(
            scopeXML: "<response><PAGE_SECURITY><ADMIN_PW>SET</ADMIN_PW><SCOPE>RUI_NETTOOL</SCOPE></PAGE_SECURITY></response>",
            restrictionsXML: "<response><PAGE_SECURITY><STATUS>CLEAR</STATUS><COPY>CLEAR</COPY><PRINT>CLEAR</PRINT></PAGE_SECURITY></response>",
            tlsInfoXML: tlsXML,
            tlsFoundXML: "<response><PAGE_TLS><CERT_FOUND>0</CERT_FOUND></PAGE_TLS></response>",
            tlsCsrXML: "<response><PAGE_TLS><CSR_CREATED>0</CSR_CREATED></PAGE_TLS></response>"
        )
        #expect(sec.adminPasswordSet == true)
        #expect(sec.tlsCert.keyBits == "2048")
        #expect(sec.tlsCert.serialNumber == "00 AD 41")
    }

    @Test("AirPrint validation enforces Canon MX490 ASCII length & DMS bounds")
    func testAirPrintValidation() {
        var bad = RUIAirPrintSettings()
        bad.bonjourName = " LeadingSpace"
        #expect(throws: RemoteUIError.self) { try bad.validate() }

        bad.bonjourName = "Canon MX490"
        bad.locationNote = "WayTooLongLocationStringOver15Chars"
        #expect(throws: RemoteUIError.self) { try bad.validate() }

        bad.locationNote = "Home Office"
        #expect(throws: Never.self) { try bad.validate() }
    }

    @Test("Remote UI write result checker handles RW_POLLING, NO_IDLE busy, BST_STATE=4 attention, LOCKED, and RW_NG")
    func testWriteResultChecker() throws {
        let syncOK = try RemoteUIClient.checkWriteResult("<response><RESULT>RW_OK</RESULT></response>", acceptedResults: ["RW_OK"])
        #expect(syncOK == false)

        let needsPoll = try RemoteUIClient.checkWriteResult("<response><RESULT>RW_POLLING</RESULT><BST_STATE>0</BST_STATE></response>", acceptedResults: ["WR_PAGE_APP"])
        #expect(needsPoll == true)

        #expect(throws: RemoteUIError.locked) {
            try RemoteUIClient.checkWriteResult("<response><RESULT>LOCKED</RESULT></response>", acceptedResults: ["RW_OK"])
        }
        #expect(throws: RemoteUIError.printerBusy(detail: "NO_IDLE")) {
            try RemoteUIClient.checkWriteResult("<response><RESULT>RW_NG</RESULT><WARNING_ID>NO_IDLE</WARNING_ID><BST_STATE>2</BST_STATE></response>", acceptedResults: ["RW_OK"])
        }
        #expect(throws: RemoteUIError.printerAttentionRequired(warningID: "WARNING_NETWORK_UPDATE_INFO", errDispState: "HTTP_ERR_DISP_DWS_ETC")) {
            try RemoteUIClient.checkWriteResult("<response><RESULT>RW_NG</RESULT><ERR_DISP_STATE>HTTP_ERR_DISP_DWS_ETC</ERR_DISP_STATE><WARNING_ID>WARNING_NETWORK_UPDATE_INFO</WARNING_ID><BST_STATE>4</BST_STATE></response>", acceptedResults: ["RW_OK"])
        }
        #expect(throws: RemoteUIError.self) {
            try RemoteUIClient.checkWriteResult("<response><RESULT>RW_NG</RESULT><DETAIL>FAX</DETAIL></response>", acceptedResults: ["RW_OK"])
        }
    }

    @Test("Printer status XML parser decodes BST_STATE & TLS cert request validation enforces MX490 charset")
    func testPrinterStatusAndTLSValidation() {
        let prnXML = "<response><PAGE_PRNINFO><ERR_DISP_STATE>HTTP_ERR_DISP_DWS_ETC</ERR_DISP_STATE><WARNING_ID>WARNING_NETWORK_UPDATE_INFO</WARNING_ID><BST_STATE>4</BST_STATE><BATTERYREST>AC_ON</BATTERYREST><MODE>NORMAL</MODE></PAGE_PRNINFO></response>"
        let st = RemoteUIClient.parsePrinterStatus(prnXML)
        #expect(st.bstState == 4)
        #expect(st.requiresPanelAttention == true)
        #expect(st.warningID == "WARNING_NETWORK_UPDATE_INFO")

        var req = RUITLSCertRequest()
        req.commonName = "Invalid Space CN"
        #expect(throws: RemoteUIError.self) { try req.validate() }
        req.commonName = "Canon-MX490.local"
        req.country = "USA"
        #expect(throws: RemoteUIError.self) { try req.validate() }
        req.country = "US"
        #expect(throws: Never.self) { try req.validate() }
    }
}

@Suite("Usage Statistics, Persistent History & CUPS Job Analytics")
struct UsageAnalyticsTests {
    @Test("UsageHistoryStore persists ink samples, detects cartridge refills, deduplicates jobs, and exports CSV/JSON")
    func testUsageHistoryStorePersistenceAndRefillDetection() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("pixmabar_usage_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let dbURL = tmpDir.appendingPathComponent("usage-history.json")

        let store = UsageHistoryStore(fileURL: dbURL)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // First sample always records
        let r1 = store.recordInkSample(printerKey: "p1", blackPercent: 80, colorPercent: 50, blackHealth: "SET", colorHealth: "SET", wifiSignalPercent: 92, uptimeSeconds: 1000, bwOnlyMode: false, at: t0)
        #expect(r1 == true)

        // Identical sample 60s later is throttled
        let r2 = store.recordInkSample(printerKey: "p1", blackPercent: 80, colorPercent: 50, blackHealth: "SET", colorHealth: "SET", wifiSignalPercent: 92, uptimeSeconds: 1060, bwOnlyMode: false, at: t0.addingTimeInterval(60))
        #expect(r2 == false)

        // Level drop records immediately even within 120s
        let r3 = store.recordInkSample(printerKey: "p1", blackPercent: 70, colorPercent: 30, blackHealth: "SET", colorHealth: "SET", wifiSignalPercent: 90, uptimeSeconds: 1120, bwOnlyMode: false, at: t0.addingTimeInterval(120))
        #expect(r3 == true)

        // Cartridge replacement jump (+70% on color) logs a refill event!
        let r4 = store.recordInkSample(printerKey: "p1", blackPercent: 65, colorPercent: 100, blackHealth: "SET", colorHealth: "SET", wifiSignalPercent: 95, uptimeSeconds: 90_000, bwOnlyMode: false, at: t0.addingTimeInterval(86_400))
        #expect(r4 == true)

        // Job deduplication prefers CUPS record over near-simultaneous sparse Printer IPP job
        let ippJob = UsageJobRecord(id: "ipp:p1:7:1", jobID: 7, printerKey: "p1", name: "Print Job #7", startedAt: t0, completedAt: t0.addingTimeInterval(30), pages: 2, colorCategory: .blackAndWhite, source: .printerIPP)
        let cupsJob = UsageJobRecord(id: "cups:Canon_MX490_series:7", jobID: 7, printerKey: "p1", name: "Invoice.pdf", appName: "Preview", startedAt: t0, completedAt: t0.addingTimeInterval(40), pages: 2, colorCategory: .blackAndWhite, mediaSize: "Letter", payloadKB: 840, source: .cupsMacOS)
        let colorJob = UsageJobRecord(id: "cups:Canon_MX490_series:8", jobID: 8, printerKey: "p1", name: "Photo.jpg", appName: "Photos", startedAt: t0.addingTimeInterval(3600), completedAt: t0.addingTimeInterval(3660), pages: 1, colorCategory: .color, mediaSize: "4x6", payloadKB: 2400, source: .cupsMacOS)

        #expect(store.upsertJobs([ippJob]) == true)
        #expect(store.upsertJobs([cupsJob, colorJob]) == true)

        // Reload from disk to verify atomic persistence
        let reloaded = UsageHistoryStore(fileURL: dbURL)
        let db = reloaded.snapshot()
        #expect(db.inkSamples.count == 3)
        #expect(db.replacements.count == 1)
        #expect(db.replacements[0].isColor == true)
        #expect(db.replacements[0].previousPercent == 30)
        #expect(db.replacements[0].newPercent == 100)
        #expect(db.jobs.count == 2)
        #expect(db.jobs.contains(where: { $0.name == "Invoice.pdf" && $0.source == .cupsMacOS }))

        // Analytics engine computes net ink drops (ignoring refill jumps!) and exact B&W/Color splits
        let snap = UsageAnalyticsEngine.compute(
            database: db,
            range: .days7,
            colorFilter: .all,
            liveBlackPercent: 65,
            liveColorPercent: 100,
            liveWiFiPercent: 95,
            now: t0.addingTimeInterval(86_400)
        )
        #expect(snap.totalPagesAll == 3)
        #expect(snap.bwPages == 2)
        #expect(snap.colorPages == 1)
        #expect(snap.blackDeltaInRange == 15) // 80->70->65 = 15% net drop
        #expect(snap.colorDeltaInRange == 20) // 50->30 = 20% drop, refill 30->100 NOT subtracted!
        #expect(snap.appBreakdown.count == 2)

        let csv = reloaded.exportCSV()
        #expect(csv.contains("Invoice.pdf"))
        #expect(csv.contains("Photo.jpg"))
        let json = try reloaded.exportJSON()
        #expect(!json.isEmpty)
    }

    @Test("CUPSBridge IPP completed job parser distinguishes Grayscale (B&W) from Color jobs")
    func testCUPSCompletedJobParsing() {
        let g1 = IPPAttributeGroup(tag: IPPGroupTag.jobAttributes.rawValue, attributes: [
            "job-id": [.integer(11)],
            "job-state": [.enumValue(9)],
            "time-at-creation": [.integer(1_795_739_250)],
            "time-at-completed": [.integer(1_795_739_323)],
            "job-impressions-completed": [.integer(3)],
            "job-k-octets": [.integer(1682)],
            "ColorModel": [.string("Gray")],
            "media": [.string("Letter")],
            "com.apple.print.JobInfo.PMApplicationName": [.string("Preview")],
        ])
        let g2 = IPPAttributeGroup(tag: IPPGroupTag.jobAttributes.rawValue, attributes: [
            "job-id": [.integer(12)],
            "job-state": [.enumValue(9)],
            "time-at-creation": [.integer(1_795_740_000)],
            "time-at-completed": [.integer(1_795_740_090)],
            "job-impressions-completed": [.integer(1)],
            "job-k-octets": [.integer(2400)],
            "ColorModel": [.string("RGB")],
            "media": [.string("4x6")],
            "job-name": [.string("Poster.png")],
        ])
        let fakeResp = IPPResponse(versionMajor: 2, versionMinor: 0, statusCode: 0x0000, requestID: 1, groups: [g1, g2])
        let parsed = CUPSBridge.parseCUPSCompletedJobs(fakeResp, queueName: "Canon_MX490_series", printerKey: "mx490")

        #expect(parsed.count == 2)
        let bw = parsed.first(where: { $0.jobID == 11 })
        let cl = parsed.first(where: { $0.jobID == 12 })
        #expect(bw?.colorCategory == .blackAndWhite)
        #expect(bw?.pages == 3)
        #expect(bw?.durationSeconds == 73)
        #expect(bw?.appName == "Preview")
        #expect(cl?.colorCategory == .color)
        #expect(cl?.name == "Poster.png")
        #expect(cl?.mediaSize == "4x6")
    }
}

@Suite("Adaptive Power & Battery-Saver Sync Policy")
struct AdaptiveSyncPolicyTests {
    @Test("System sleep pauses all background timers")
    func testSleepPausesAllTimers() {
        let sched = AdaptiveSyncPolicy.compute(for: SyncPowerState(
            onBattery: false,
            isLowPowerMode: false,
            isSystemSleeping: true,
            isUIVisible: true,
            isActiveJobInFlight: true,
            isPushSubscribed: true,
            smartBatterySaverEnabled: true,
            userPollingIntervalSeconds: 5
        ))
        #expect(sched.bjnpHeartbeatSeconds == nil)
        #expect(sched.fullSyncSeconds == nil)
        #expect(sched.modeLabel.contains("Sleep"))
    }

    @Test("Hidden on battery or Low Power Mode aggressively throttles even when user picks 5s")
    func testBackgroundBatteryThrottling() {
        let battPush = AdaptiveSyncPolicy.compute(for: SyncPowerState(
            onBattery: true,
            isLowPowerMode: false,
            isSystemSleeping: false,
            isUIVisible: false,
            isActiveJobInFlight: false,
            isPushSubscribed: true,
            smartBatterySaverEnabled: true,
            userPollingIntervalSeconds: 5
        ))
        #expect(battPush.bjnpHeartbeatSeconds == 60)
        #expect(battPush.fullSyncSeconds == 180)

        let lowPower = AdaptiveSyncPolicy.compute(for: SyncPowerState(
            onBattery: true,
            isLowPowerMode: true,
            isSystemSleeping: false,
            isUIVisible: false,
            isActiveJobInFlight: false,
            isPushSubscribed: true,
            smartBatterySaverEnabled: true,
            userPollingIntervalSeconds: 5
        ))
        #expect(lowPower.bjnpHeartbeatSeconds == 120)
        #expect(lowPower.fullSyncSeconds == 300)
    }

    @Test("Opening UI on AC or running an active job restores fast live tracking")
    func testVisibleAndActiveJobFastTracking() {
        let acVisible = AdaptiveSyncPolicy.compute(for: SyncPowerState(
            onBattery: false,
            isLowPowerMode: false,
            isSystemSleeping: false,
            isUIVisible: true,
            isActiveJobInFlight: false,
            isPushSubscribed: true,
            smartBatterySaverEnabled: true,
            userPollingIntervalSeconds: 5
        ))
        #expect(acVisible.bjnpHeartbeatSeconds == 3)
        #expect(acVisible.fullSyncSeconds == 5)

        let activeJobLowPower = AdaptiveSyncPolicy.compute(for: SyncPowerState(
            onBattery: true,
            isLowPowerMode: true,
            isSystemSleeping: false,
            isUIVisible: false,
            isActiveJobInFlight: true,
            isPushSubscribed: true,
            smartBatterySaverEnabled: true,
            userPollingIntervalSeconds: 5
        ))
        #expect(activeJobLowPower.bjnpHeartbeatSeconds == 4)
        #expect(activeJobLowPower.fullSyncSeconds == 5)
    }

    @Test("PrinterTelemetry.hasMeaningfulChange ignores updatedAt & sub-minute uptime jitter")
    func testTelemetryDiffSuppressesRedundantPublishes() {
        let bk = InkCartridge(slotCode: "BK", name: "Black", modelPartNumber: "PG-245", levelPercent: 70, hexColors: ["#101010"], health: .ok)
        let t1 = PrinterTelemetry(
            updatedAt: Date(timeIntervalSince1970: 1000),
            operationalState: .idle,
            uptimeSeconds: 3605,
            cartridges: [bk]
        )
        var t2 = t1
        t2.updatedAt = Date(timeIntervalSince1970: 1005)
        t2.uptimeSeconds = 3610 // Still "1h 0m"
        #expect(t2.hasMeaningfulChange(comparedTo: t1) == false)

        var t3 = t1
        t3.cartridges = [InkCartridge(slotCode: "BK", name: "Black", modelPartNumber: "PG-245", levelPercent: 69, hexColors: ["#101010"], health: .ok)]
        #expect(t3.hasMeaningfulChange(comparedTo: t1) == true)

        var t4 = t1
        t4.operationalState = .processing
        #expect(t4.hasMeaningfulChange(comparedTo: t1) == true)
    }
}

@Suite("Scan Post-Processing Filters, Intensity Swatches & Cropping")
struct ScanImageProcessorTests {
    private static func makeSyntheticDocumentJPEG(width: Int = 240, height: Int = 320) throws -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw RasterizerError.failedToLoadDocument("Could not allocate test CGContext")
        }
        // Uneven shadowed off-white paper gradient
        for y in 0..<height {
            let shade = 0.62 + 0.28 * (Double(y) / Double(height))
            ctx.setFillColor(red: shade, green: shade * 0.97, blue: shade * 0.92, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: y, width: width, height: 1))
        }
        // Dark text-like bars + colored highlighter stripe
        ctx.setFillColor(red: 0.12, green: 0.12, blue: 0.14, alpha: 1.0)
        for row in stride(from: 40, to: 260, by: 24) {
            ctx.fill(CGRect(x: 24, y: row, width: width - 48, height: 6))
        }
        ctx.setFillColor(red: 0.1, green: 0.55, blue: 0.92, alpha: 1.0)
        ctx.fill(CGRect(x: 30, y: 120, width: 120, height: 18))

        guard let cg = ctx.makeImage() else {
            throw RasterizerError.failedToLoadDocument("Could not create test CGImage")
        }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw RasterizerError.failedToLoadDocument("Could not create JPEG destination")
        }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw RasterizerError.failedToLoadDocument("Could not finalize test JPEG")
        }
        return data as Data
    }

    private static func averageLuminance(of cg: CGImage) -> Double {
        let w = cg.width
        let h = cg.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &buf,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 0 }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = 0.0
        for i in stride(from: 0, to: buf.count, by: 4) {
            sum += 0.299 * Double(buf[i]) + 0.587 * Double(buf[i + 1]) + 0.114 * Double(buf[i + 2])
        }
        return sum / Double(w * h)
    }

    @Test("All 4 scan filter modes and 5 tonal intensity swatches render cleanly with monotonic brightness progression")
    func testFilterModesAndIntensityLevels() throws {
        let jpeg = try Self.makeSyntheticDocumentJPEG()
        ScanImageProcessor.clearCache()

        for mode in ScanPostColorMode.allCases {
            var lumByLevel: [Double] = []
            for level in 1...5 {
                let page = ScannedPage(
                    pageNumber: 1,
                    rawJPEGData: jpeg,
                    dpi: 300,
                    postColorMode: mode,
                    filterIntensity: level
                )
                let cg = ScanImageProcessor.renderProcessedCGImage(for: page)
                #expect(cg != nil)
                #expect(cg?.width == 240)
                #expect(cg?.height == 320)
                if let cg {
                    lumByLevel.append(Self.averageLuminance(of: cg))
                }
            }
            #expect(lumByLevel.count == 5)
            // Level 5 (Lightest/Cleanest) must be brighter than Level 1 (Darkest/Boldest) across all modes
            #expect(lumByLevel[4] > lumByLevel[0])
        }
    }

    @Test("Normalized crop rect clamps safely, reduces output dimensions, and can be bypassed while editing")
    func testNormalizedCropAndStraighten() throws {
        let jpeg = try Self.makeSyntheticDocumentJPEG(width: 200, height: 300)
        let badCrop = ScanCropRect(x: -0.2, y: 0.95, width: 2.0, height: 0.01).clamped()
        #expect(badCrop.x >= 0)
        #expect(badCrop.y <= 0.92)
        #expect(badCrop.width <= 1.0 - badCrop.x + 0.0001)
        #expect(badCrop.height >= 0.08)

        let page = ScannedPage(
            pageNumber: 1,
            rawJPEGData: jpeg,
            dpi: 300,
            straightenDegrees: 3.5,
            postColorMode: .documentBW,
            filterIntensity: 3,
            sharpness: 0.5,
            cropRect: ScanCropRect(x: 0.1, y: 0.2, width: 0.5, height: 0.5)
        )
        let cropped = ScanImageProcessor.renderProcessedCGImage(for: page, applyCrop: true)
        let uncropped = ScanImageProcessor.renderProcessedCGImage(for: page, applyCrop: false)
        #expect(cropped != nil)
        #expect(uncropped != nil)
        #expect(cropped?.width == 100)
        #expect(cropped?.height == 150)
        #expect(uncropped?.width == 200)
        #expect(uncropped?.height == 300)
    }

    @Test("ScanPostColorMode decodes legacy 'Document B&W' persisted values cleanly")
    func testScanPostColorModeLegacyDecode() throws {
        let legacyJSON = Data("\"Document B&W\"".utf8)
        let decoded = try JSONDecoder().decode(ScanPostColorMode.self, from: legacyJSON)
        #expect(decoded == .documentBW)
    }

    @Test("ScanCanvasZoom clamps scale, steps cleanly, and keeps cursor anchor stationary while clamping pan")
    func testScanCanvasZoomMath() {
        #expect(ScanCanvasZoom.clampScale(0.05) == ScanCanvasZoom.minScale)
        #expect(ScanCanvasZoom.clampScale(20.0) == ScanCanvasZoom.maxScale)
        #expect(ScanCanvasZoom.zoomIn(from: 1.0) == 1.25)
        #expect(abs(ScanCanvasZoom.zoomOut(from: 1.25) - 1.0) < 0.0001)

        let fitted = CGRect(x: 100, y: 50, width: 400, height: 500)
        let viewport = CGSize(width: 600, height: 600)

        // Zooming out / fitting resets pan to zero
        let fitPan = ScanCanvasZoom.clampPan(CGSize(width: 80, height: -40), fittedSize: fitted.size, scale: 1.0, viewportSize: viewport)
        #expect(fitPan == .zero)

        // Zooming in around an off-center cursor shifts pan toward that corner
        let anchor = CGPoint(x: fitted.maxX - 40, y: fitted.minY + 40)
        let z = ScanCanvasZoom.zoomed(
            currentScale: 1.0,
            currentPan: .zero,
            to: 2.0,
            around: anchor,
            fittedRect: fitted,
            viewportSize: viewport
        )
        #expect(z.scale == 2.0)
        #expect(z.pan.width < 0)  // Shift image left so right-edge anchor stays under cursor
        #expect(z.pan.height > 0) // Shift image down so top-edge anchor stays under cursor
    }

    @Test("Multi-page stitching exports single multi-page PDF, stitched vertical image, or separate files")
    func testMultiPageStitchingAndExport() throws {
        let jpeg1 = try Self.makeSyntheticDocumentJPEG(width: 120, height: 160)
        let jpeg2 = try Self.makeSyntheticDocumentJPEG(width: 160, height: 200)
        let pages = [
            ScannedPage(pageNumber: 1, rawJPEGData: jpeg1, dpi: 300, postColorMode: .documentBW, filterIntensity: 3),
            ScannedPage(pageNumber: 2, rawJPEGData: jpeg2, dpi: 300, postColorMode: .documentColor, filterIntensity: 3),
        ]

        // 1. Direct vertical stitch dimensions
        let stitched = ScanImageProcessor.stitchPagesVertically(pages, spacingPx: 10)
        #expect(stitched?.width == 160)
        #expect(stitched?.height == 370)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("pixmabar_stitch_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 2. Stitched single PNG
        let stitchedPNG = tmpDir.appendingPathComponent("stitched.png")
        try ScanImageProcessor.exportPages(pages, format: .png, stitchAsSingleDocument: true, to: stitchedPNG)
        let src = CGImageSourceCreateWithURL(stitchedPNG as CFURL, nil)
        let img = src.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        #expect(img?.width == 160)
        #expect(img?.height == 360)

        // 3. Separate PNG files
        let splitPNG = tmpDir.appendingPathComponent("split.png")
        try ScanImageProcessor.exportPages(pages, format: .png, stitchAsSingleDocument: false, to: splitPNG)
        #expect(FileManager.default.fileExists(atPath: tmpDir.appendingPathComponent("split-1.png").path))
        #expect(FileManager.default.fileExists(atPath: tmpDir.appendingPathComponent("split-2.png").path))

        // 4. Stitched multi-page PDF vs split PDFs
        let singlePDF = tmpDir.appendingPathComponent("combined.pdf")
        try ScanImageProcessor.exportPages(pages, format: .pdf, stitchAsSingleDocument: true, to: singlePDF)
        #expect(PDFDocument(url: singlePDF)?.pageCount == 2)

        let splitPDF = tmpDir.appendingPathComponent("parts.pdf")
        try ScanImageProcessor.exportPages(pages, format: .pdf, stitchAsSingleDocument: false, to: splitPDF)
        #expect(PDFDocument(url: tmpDir.appendingPathComponent("parts-1.pdf"))?.pageCount == 1)
        #expect(PDFDocument(url: tmpDir.appendingPathComponent("parts-2.pdf"))?.pageCount == 1)
    }

    @Test("Zoom framing converts zoomed-in views to lossless crops and zoomed-out views to white-margin page scale")
    func testZoomFramingAndWhiteMarginScale() throws {
        let fitted = CGRect(x: 0, y: 0, width: 400, height: 600)
        let available = fitted
        let bounds = fitted

        // 1. Zoomed in 200% centered -> center 50% crop
        let zoomedIn = ScanCanvasZoom.appliedFraming(
            cropRect: .full,
            contentScale: 1.0,
            zoomScale: 2.0,
            panOffset: .zero,
            fittedRect: fitted,
            availableRect: available,
            canvasBounds: bounds
        )
        #expect(abs(zoomedIn.contentScale - 1.0) < 0.001)
        #expect(abs(zoomedIn.cropRect.x - 0.25) < 0.005)
        #expect(abs(zoomedIn.cropRect.y - 0.25) < 0.005)
        #expect(abs(zoomedIn.cropRect.width - 0.5) < 0.005)
        #expect(abs(zoomedIn.cropRect.height - 0.5) < 0.005)

        // 2. Zoomed in 200% panned right/down (positive pan shifts image right/down -> reveals top-left)
        let pannedTopLeft = ScanCanvasZoom.appliedFraming(
            cropRect: .full,
            contentScale: 1.0,
            zoomScale: 2.0,
            panOffset: CGSize(width: 200, height: 300),
            fittedRect: fitted,
            availableRect: available,
            canvasBounds: bounds
        )
        #expect(pannedTopLeft.cropRect.x < 0.05)
        #expect(pannedTopLeft.cropRect.y < 0.05)

        // 3. Zoomed out 50% -> keeps cropRect intact and shrinks contentScale to 0.5
        let zoomedOut = ScanCanvasZoom.appliedFraming(
            cropRect: .full,
            contentScale: 1.0,
            zoomScale: 0.5,
            panOffset: .zero,
            fittedRect: fitted,
            availableRect: available,
            canvasBounds: bounds
        )
        #expect(zoomedOut.cropRect.isFullImage)
        #expect(abs(zoomedOut.contentScale - 0.5) < 0.001)

        // 4. Zooming back in 150% on a 50%-scaled page trims white margins -> contentScale ~0.75
        let trimMargins = ScanCanvasZoom.appliedFraming(
            cropRect: .full,
            contentScale: 0.5,
            zoomScale: 1.5,
            panOffset: .zero,
            fittedRect: fitted,
            availableRect: available,
            canvasBounds: bounds
        )
        #expect(trimMargins.cropRect.isFullImage)
        #expect(abs(trimMargins.contentScale - 0.75) < 0.01)

        // 5. Zooming in 400% on a 50%-scaled page crops into the center 50% of the inner scan
        let cropThroughMargin = ScanCanvasZoom.appliedFraming(
            cropRect: .full,
            contentScale: 0.5,
            zoomScale: 4.0,
            panOffset: .zero,
            fittedRect: fitted,
            availableRect: available,
            canvasBounds: bounds
        )
        #expect(abs(cropThroughMargin.contentScale - 1.0) < 0.001)
        #expect(abs(cropThroughMargin.cropRect.width - 0.5) < 0.01)
        #expect(abs(cropThroughMargin.cropRect.height - 0.5) < 0.01)

        // 6. Rendered page with contentScale = 0.5 preserves full canvas dimensions with pure-white outer corner
        let jpeg = try Self.makeSyntheticDocumentJPEG(width: 200, height: 300)
        var page = ScannedPage(
            pageNumber: 1,
            rawJPEGData: jpeg,
            dpi: 300,
            postColorMode: .documentBW,
            filterIntensity: 1,
            contentScale: 0.5
        )
        let scaledCG = ScanImageProcessor.renderProcessedCGImage(for: page)
        #expect(scaledCG?.width == 200)
        #expect(scaledCG?.height == 300)
        if let cg = scaledCG {
            var pixel = [UInt8](repeating: 0, count: 4)
            let cs = CGColorSpaceCreateDeviceRGB()
            if let ctx = CGContext(
                data: &pixel,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 200, height: 300))
                #expect(pixel[0] >= 250 && pixel[1] >= 250 && pixel[2] >= 250)
            }
        }

        // 7. Reset clears contentScale back to 1.0
        page.resetEnhancements()
        #expect(page.contentScale == 1.0)
        #expect(page.cropRect.isFullImage)
    }

    @Test("Output Size scale resizes exported PNG/stitched images and reduces PDF size while preserving layout")
    func testOutputSizeScaleExport() throws {
        let jpeg1 = try Self.makeSyntheticDocumentJPEG(width: 120, height: 160)
        let jpeg2 = try Self.makeSyntheticDocumentJPEG(width: 160, height: 200)
        let page1 = ScannedPage(pageNumber: 1, rawJPEGData: jpeg1, dpi: 300, postColorMode: .documentColor, filterIntensity: 3)
        let page2 = ScannedPage(pageNumber: 2, rawJPEGData: jpeg2, dpi: 300, postColorMode: .documentColor, filterIntensity: 3)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("pixmabar_scale_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 1. Single PNG at 50% and 200%
        let halfPNG = tmpDir.appendingPathComponent("half.png")
        try ScanImageProcessor.exportPages([page1], format: .png, outputScale: ScanExportScale.percent50.factor, to: halfPNG)
        let halfImg = CGImageSourceCreateWithURL(halfPNG as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        #expect(halfImg?.width == 60)
        #expect(halfImg?.height == 80)

        let doublePNG = tmpDir.appendingPathComponent("double.png")
        try ScanImageProcessor.exportPages([page1], format: .png, outputScale: ScanExportScale.percent200.factor, to: doublePNG)
        let doubleImg = CGImageSourceCreateWithURL(doublePNG as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        #expect(doubleImg?.width == 240)
        #expect(doubleImg?.height == 320)

        // 2. Stitched 2-page PNG at 50% + header-only dimension estimate match
        let stitchedHalf = tmpDir.appendingPathComponent("stitched_half.png")
        try ScanImageProcessor.exportPages([page1, page2], format: .png, stitchAsSingleDocument: true, outputScale: 0.5, to: stitchedHalf)
        let stitchedImg = CGImageSourceCreateWithURL(stitchedHalf as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        #expect(stitchedImg?.width == 80)
        #expect(stitchedImg?.height == 180)

        let est = ScanImageProcessor.estimatedOutputPixels(
            for: [page1, page2],
            format: .png,
            stitchAsSingleDocument: true,
            outputScale: 0.5
        )
        #expect(est?.width == 80)
        #expect(est?.height == 180)

        // 3. PDF at 50% keeps the same physical page point dimensions while shrinking file size
        let fullPDF = tmpDir.appendingPathComponent("full.pdf")
        let halfPDF = tmpDir.appendingPathComponent("half.pdf")
        try ScanImageProcessor.exportPages([page1], format: .pdf, outputScale: 1.0, to: fullPDF)
        try ScanImageProcessor.exportPages([page1], format: .pdf, outputScale: 0.5, to: halfPDF)

        let fullDoc = PDFDocument(url: fullPDF)
        let halfDoc = PDFDocument(url: halfPDF)
        #expect(fullDoc?.pageCount == 1)
        #expect(halfDoc?.pageCount == 1)
        if let fBounds = fullDoc?.page(at: 0)?.bounds(for: .mediaBox),
           let hBounds = halfDoc?.page(at: 0)?.bounds(for: .mediaBox) {
            #expect(abs(fBounds.width - hBounds.width) < 1.0)
            #expect(abs(fBounds.height - hBounds.height) < 1.0)
        }
        let fullSize = (try? Data(contentsOf: fullPDF).count) ?? 0
        let halfSize = (try? Data(contentsOf: halfPDF).count) ?? 0
        #expect(halfSize > 0 && halfSize < fullSize)
    }

    @Test("Multi-page joint export & stitching combines every page's independent edits and per-page live zooms")
    func testMultiPageCombinedSettingsAndPerPageZooms() throws {
        let jpeg1 = try Self.makeSyntheticDocumentJPEG(width: 200, height: 300)
        let jpeg2 = try Self.makeSyntheticDocumentJPEG(width: 200, height: 300)

        // Page 1: Grayscale, rotated 90° (300x200), brightness +0.10, zoomed IN 200% (crops to 150x100)
        let rect1 = CGRect(x: 0, y: 0, width: 300, height: 200)
        let page1 = ScannedPage(
            pageNumber: 1,
            rawJPEGData: jpeg1,
            dpi: 300,
            rotationDegrees: 90,
            postColorMode: .grayscale,
            filterIntensity: 4,
            brightness: 0.10,
            viewportState: ScanViewportState(
                zoomScale: 2.0,
                panX: 0,
                panY: 0,
                fittedRect: rect1,
                availableRect: rect1,
                canvasBounds: rect1
            )
        )

        // Page 2: B/W, straighten +2°, zoomed OUT 50% (keeps 200x300 page with white margins around shrunk scan)
        let rect2 = CGRect(x: 0, y: 0, width: 200, height: 300)
        let page2 = ScannedPage(
            pageNumber: 2,
            rawJPEGData: jpeg2,
            dpi: 300,
            straightenDegrees: 2.0,
            postColorMode: .documentBW,
            filterIntensity: 2,
            viewportState: ScanViewportState(
                zoomScale: 0.5,
                panX: 0,
                panY: 0,
                fittedRect: rect2,
                availableRect: rect2,
                canvasBounds: rect2
            )
        )

        let pages = [page1, page2]
        let desc = ScanImageProcessor.estimatedOutputDescription(
            for: pages,
            format: .png,
            stitchAsSingleDocument: true,
            outputScale: 1.0,
            applyLiveZoom: true
        )
        #expect(desc == "200 × 400 px (stitched)")

        let summary = ScanImageProcessor.combinedSettingsSummary(for: pages, includeLiveZoom: true)
        #expect(summary.contains("P1"))
        #expect(summary.contains("90°"))
        #expect(summary.contains("200% zoom"))
        #expect(summary.contains("P2"))
        #expect(summary.contains("50% zoom"))

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("pixmabar_combined_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 1. Stitched single PNG combines Page 1 (150x100) + Page 2 (200x300 with white margins) -> 200x400
        let stitchedPNG = tmpDir.appendingPathComponent("joint.png")
        try ScanImageProcessor.exportPages(
            pages,
            format: .png,
            stitchAsSingleDocument: true,
            outputScale: 1.0,
            applyLiveZoom: true,
            to: stitchedPNG
        )
        let img = CGImageSourceCreateWithURL(stitchedPNG as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        #expect(img?.width == 200)
        #expect(img?.height == 400)

        // Verify Page 2's bottom-left margin corner in the stitched PNG is pure white
        if let cg = img {
            var pixel = [UInt8](repeating: 0, count: 4)
            let cs = CGColorSpaceCreateDeviceRGB()
            if let ctx = CGContext(
                data: &pixel,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 200, height: 400))
                #expect(pixel[0] >= 250 && pixel[1] >= 250 && pixel[2] >= 250)
            }
        }

        // 2. Stitched multi-page PDF preserves BOTH pages' independent framing, orientation, and zoom
        let jointPDF = tmpDir.appendingPathComponent("joint.pdf")
        try ScanImageProcessor.exportPages(
            pages,
            format: .pdf,
            stitchAsSingleDocument: true,
            outputScale: 0.5,
            applyLiveZoom: true,
            to: jointPDF
        )
        let pdf = PDFDocument(url: jointPDF)
        #expect(pdf?.pageCount == 2)
        if let p0 = pdf?.page(at: 0)?.bounds(for: .mediaBox),
           let p1 = pdf?.page(at: 1)?.bounds(for: .mediaBox) {
            #expect(p0.width > p0.height) // Page 1: rotated 90° + zoomed 200% (150x100 landscape)
            #expect(p1.height > p1.width) // Page 2: portrait 200x300 with 50% white margins
        }

        // 3. ScanExportMode target resolution cleanly switches between Combined, Separate, and Current Page
        let combined = ScanImageProcessor.resolveExportTarget(allPages: pages, selectedPageID: page1.id, mode: .combined)
        #expect(combined.pages.count == 2)
        #expect(combined.stitchAsSingleDocument == true)

        let separate = ScanImageProcessor.resolveExportTarget(allPages: pages, selectedPageID: page1.id, mode: .separateFiles)
        #expect(separate.pages.count == 2)
        #expect(separate.stitchAsSingleDocument == false)

        let currentOnly = ScanImageProcessor.resolveExportTarget(allPages: pages, selectedPageID: page2.id, mode: .currentPageOnly)
        #expect(currentOnly.pages.count == 1)
        #expect(currentOnly.pages[0].id == page2.id)
        #expect(currentOnly.stitchAsSingleDocument == true)
    }

    @Test("Per-page export checkboxes filter subsets and create-subfolder writes numbered separate files cleanly")
    func testSubsetSelectionAndSeparateSubfolderExport() throws {
        let jpeg = try Self.makeSyntheticDocumentJPEG(width: 120, height: 160)
        let p1 = ScannedPage(pageNumber: 1, rawJPEGData: jpeg, dpi: 300, includedInExport: false)
        let p2 = ScannedPage(pageNumber: 2, rawJPEGData: jpeg, dpi: 300, includedInExport: true)
        let p3 = ScannedPage(pageNumber: 3, rawJPEGData: jpeg, dpi: 300, includedInExport: false)
        let p4 = ScannedPage(pageNumber: 4, rawJPEGData: jpeg, dpi: 300, includedInExport: true)
        let allPages = [p1, p2, p3, p4]

        // Subset filtering in Combined and Separate modes respects includedInExport; Current Page ignores checkboxes
        let combinedSubset = ScanImageProcessor.resolveExportTarget(allPages: allPages, selectedPageID: p1.id, mode: .combined)
        #expect(combinedSubset.pages.map(\.pageNumber) == [2, 4])
        #expect(combinedSubset.stitchAsSingleDocument == true)

        let separateSubset = ScanImageProcessor.resolveExportTarget(allPages: allPages, selectedPageID: p1.id, mode: .separateFiles)
        #expect(separateSubset.pages.map(\.pageNumber) == [2, 4])
        #expect(separateSubset.stitchAsSingleDocument == false)

        let currentOnly = ScanImageProcessor.resolveExportTarget(allPages: allPages, selectedPageID: p1.id, mode: .currentPageOnly)
        #expect(currentOnly.pages.map(\.pageNumber) == [1])
        #expect(currentOnly.stitchAsSingleDocument == true)

        // All unchecked returns empty for batch modes
        let noneSelected = allPages.map { p -> ScannedPage in
            var copy = p
            copy.includedInExport = false
            return copy
        }
        #expect(ScanImageProcessor.resolveExportTarget(allPages: noneSelected, selectedPageID: p2.id, mode: .separateFiles).pages.isEmpty)

        // Suffix helper preserves original page numbers when unique and falls back to 1...N on duplicates
        #expect(ScanImageProcessor.separateFileNumbers(for: [p2, p4]) == [2, 4])
        let dupA = ScannedPage(pageNumber: 1, rawJPEGData: jpeg, dpi: 300)
        let dupB = ScannedPage(pageNumber: 1, rawJPEGData: jpeg, dpi: 300)
        #expect(ScanImageProcessor.separateFileNumbers(for: [dupA, dupB]) == [1, 2])

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pixmabar_subfolder_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 1. Separate PDFs inside an automatically created subfolder
        let pdfDest = tmpDir.appendingPathComponent("Tax_Receipts.pdf")
        try ScanImageProcessor.exportPages(
            separateSubset.pages,
            format: .pdf,
            stitchAsSingleDocument: false,
            createSubfolderForSeparateFiles: true,
            outputScale: 1.0,
            applyLiveZoom: false,
            to: pdfDest
        )
        let expectedPDFSubfolder = ScanImageProcessor.separateExportDirectory(for: pdfDest, createSubfolder: true)
        #expect(expectedPDFSubfolder.lastPathComponent == "Tax_Receipts")
        let pdf2 = expectedPDFSubfolder.appendingPathComponent("Tax_Receipts-2.pdf")
        let pdf4 = expectedPDFSubfolder.appendingPathComponent("Tax_Receipts-4.pdf")
        #expect(FileManager.default.fileExists(atPath: pdf2.path))
        #expect(FileManager.default.fileExists(atPath: pdf4.path))
        #expect(!FileManager.default.fileExists(atPath: tmpDir.appendingPathComponent("Tax_Receipts-2.pdf").path))
        #expect(PDFDocument(url: pdf2)?.pageCount == 1)
        #expect(PDFDocument(url: pdf4)?.pageCount == 1)

        // 2. Separate JPEGs inside an automatically created subfolder
        let jpgDest = tmpDir.appendingPathComponent("ID_Batch.jpg")
        try ScanImageProcessor.exportPages(
            separateSubset.pages,
            format: .jpeg,
            stitchAsSingleDocument: false,
            createSubfolderForSeparateFiles: true,
            outputScale: 1.0,
            applyLiveZoom: false,
            to: jpgDest
        )
        let expectedJPGSubfolder = ScanImageProcessor.separateExportDirectory(for: jpgDest, createSubfolder: true)
        #expect(FileManager.default.fileExists(atPath: expectedJPGSubfolder.appendingPathComponent("ID_Batch-2.jpg").path))
        #expect(FileManager.default.fileExists(atPath: expectedJPGSubfolder.appendingPathComponent("ID_Batch-4.jpg").path))

        // 3. Flat export (createSubfolderForSeparateFiles == false) writes directly into parent directory
        let flatDest = tmpDir.appendingPathComponent("Flat_Scan.png")
        try ScanImageProcessor.exportPages(
            separateSubset.pages,
            format: .png,
            stitchAsSingleDocument: false,
            createSubfolderForSeparateFiles: false,
            outputScale: 1.0,
            applyLiveZoom: false,
            to: flatDest
        )
        #expect(FileManager.default.fileExists(atPath: tmpDir.appendingPathComponent("Flat_Scan-2.png").path))
        #expect(FileManager.default.fileExists(atPath: tmpDir.appendingPathComponent("Flat_Scan-4.png").path))
    }
}

@Suite("Google Drive OAuth PKCE & Client Config Parsing")
struct GoogleDriveClientTests {
    @Test("Parses Google Cloud Console Desktop (installed) and web client_secret JSON schemas")
    func testClientSecretJSONParsing() throws {
        let installedJSON = Data("""
        {
          "installed": {
            "client_id": "1234567890-abc.apps.googleusercontent.com",
            "project_id": "pixmabar-drive",
            "auth_uri": "https://accounts.google.com/o/oauth2/auth",
            "token_uri": "https://oauth2.googleapis.com/token",
            "client_secret": "GOCSPX-test-secret-123"
          }
        }
        """.utf8)
        let parsed = try GoogleDriveOAuthClientConfig.parseClientSecretJSON(installedJSON)
        #expect(parsed.clientID == "1234567890-abc.apps.googleusercontent.com")
        #expect(parsed.clientSecret == "GOCSPX-test-secret-123")
        #expect(parsed.projectID == "pixmabar-drive")
        #expect(parsed.isValid)

        let webJSON = Data("""
        { "web": { "client_id": "999-web.apps.googleusercontent.com", "client_secret": "sec-web" } }
        """.utf8)
        let parsedWeb = try GoogleDriveOAuthClientConfig.parseClientSecretJSON(webJSON)
        #expect(parsedWeb.clientID == "999-web.apps.googleusercontent.com")

        #expect(throws: GoogleDriveError.self) {
            _ = try GoogleDriveOAuthClientConfig.parseClientSecretJSON(Data("{\"installed\":{}}".utf8))
        }
    }

    @Test("PKCE S256 verifier/challenge, authorization URL, and loopback HTTP callback parsing")
    func testPKCEAuthURLAndLoopbackParser() {
        let pkce = GoogleDriveClient.generatePKCE()
        #expect(pkce.verifier.count >= 43)
        #expect(pkce.challenge.count == 43)
        #expect(!pkce.verifier.contains("+") && !pkce.verifier.contains("/") && !pkce.verifier.contains("="))
        #expect(!pkce.challenge.contains("+") && !pkce.challenge.contains("/") && !pkce.challenge.contains("="))

        let authURL = GoogleDriveClient.buildAuthorizationURL(
            clientID: "cid.apps.googleusercontent.com",
            redirectURI: "http://127.0.0.1:54321/callback",
            state: "xyz123",
            codeChallenge: pkce.challenge
        )
        let comps = URLComponents(url: authURL, resolvingAgainstBaseURL: false)
        let items = Dictionary(uniqueKeysWithValues: (comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(comps?.host == "accounts.google.com")
        #expect(items["client_id"] == "cid.apps.googleusercontent.com")
        #expect(items["redirect_uri"] == "http://127.0.0.1:54321/callback")
        #expect(items["code_challenge_method"] == "S256")
        #expect(items["access_type"] == "offline")
        #expect(items["scope"]?.contains("https://www.googleapis.com/auth/drive") == true)

        let reqText = "GET /callback?state=xyz123&code=4%2F0AfJohXtest&scope=email HTTP/1.1\r\nHost: 127.0.0.1:54321\r\n\r\n"
        let cb = GoogleDriveClient.parseLoopbackCallback(httpRequestText: reqText)
        #expect(cb.state == "xyz123")
        #expect(cb.code == "4/0AfJohXtest")
        #expect(cb.error == nil)

        let deniedText = "GET /callback?error=access_denied&state=xyz123 HTTP/1.1\r\n\r\n"
        let denied = GoogleDriveClient.parseLoopbackCallback(httpRequestText: deniedText)
        #expect(denied.error == "access_denied")
        #expect(denied.code == nil)
    }

    private final class InMemoryDriveBackend: GoogleDriveCredentialBackend, @unchecked Sendable {
        private let lock = NSLock()
        private var config: GoogleDriveOAuthClientConfig?
        private var tokens: GoogleDriveTokenBundle?

        init(config: GoogleDriveOAuthClientConfig?, tokens: GoogleDriveTokenBundle?) {
            self.config = config
            self.tokens = tokens
        }

        func saveClientConfig(_ config: GoogleDriveOAuthClientConfig) -> Bool {
            lock.withLock { self.config = config; return true }
        }
        func loadClientConfig() -> GoogleDriveOAuthClientConfig? {
            lock.withLock { self.config }
        }
        func deleteClientConfig() {
            lock.withLock { self.config = nil }
        }
        func saveTokenBundle(_ bundle: GoogleDriveTokenBundle) -> Bool {
            lock.withLock { self.tokens = bundle; return true }
        }
        func loadTokenBundle() -> GoogleDriveTokenBundle? {
            lock.withLock { self.tokens }
        }
        func deleteTokenBundle() {
            lock.withLock { self.tokens = nil }
        }
    }

    private final class MockDriveURLProtocol: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let handler = Self.handler else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            do {
                let (resp, data) = try handler(request)
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        override func stopLoading() {}
    }

    private static func readBody(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { buf.deallocate() }
        while stream.hasBytesAvailable {
            let n = stream.read(buf, maxLength: 4096)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        return data
    }

    @Test("GoogleDriveClient handles folder listing, folder creation, 401 token refresh, and 2-step resumable PDF upload")
    func testGoogleDriveEndToEndMockedAPI() async throws {
        let backend = InMemoryDriveBackend(
            config: GoogleDriveOAuthClientConfig(clientID: "test-cid.apps.googleusercontent.com", clientSecret: "test-secret"),
            tokens: GoogleDriveTokenBundle(
                accessToken: "stale-access-token",
                refreshToken: "valid-refresh-token",
                expiresAt: Date().addingTimeInterval(3600),
                accountEmail: "tester@example.com"
            )
        )

        final class MockState: @unchecked Sendable {
            let lock = NSLock()
            var refreshedCount = 0
            var createdFolderName: String?
            var uploadedBytes = Data()
            var uploadedParentID: String?
        }
        let state = MockState()

        MockDriveURLProtocol.handler = { req in
            let url = req.url!
            let path = url.path
            let method = req.httpMethod ?? "GET"

            // 1. OAuth token refresh endpoint
            if url.host == "oauth2.googleapis.com" && path == "/token" {
                state.lock.withLock { state.refreshedCount += 1 }
                let json = Data("""
                {"access_token":"fresh-access-token","expires_in":3600,"token_type":"Bearer","scope":"https://www.googleapis.com/auth/drive https://www.googleapis.com/auth/userinfo.email"}
                """.utf8)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, json)
            }

            // Require fresh token after rejecting stale token with 401 once
            let auth = req.value(forHTTPHeaderField: "Authorization") ?? ""
            if url.host == "www.googleapis.com" && auth == "Bearer stale-access-token" {
                let err = Data("{\"error\":{\"message\":\"Invalid Credentials\"}}".utf8)
                return (HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!, err)
            }

            // 2. Folder list / search
            if method == "GET" && path == "/drive/v3/files" {
                let query = url.query ?? ""
                if query.contains("name%3D'Receipts'") || query.contains("name='Receipts'") {
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data("{\"files\":[]}".utf8))
                }
                let list = Data("""
                {"files":[{"id":"f_other","name":"Taxes"},{"id":"f_pixma","name":"PixmaBar Scans"}]}
                """.utf8)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, list)
            }

            // 3. Create folder
            if method == "POST" && path == "/drive/v3/files" {
                let body = Self.readBody(of: req)
                if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                   let name = obj["name"] as? String {
                    state.lock.withLock { state.createdFolderName = name }
                }
                let created = Data("{\"id\":\"f_receipts\",\"name\":\"Receipts\"}".utf8)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, created)
            }

            // 4. Resumable upload initiation
            if method == "POST" && path == "/upload/drive/v3/files" {
                let body = Self.readBody(of: req)
                if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                   let parents = obj["parents"] as? [String] {
                    state.lock.withLock { state.uploadedParentID = parents.first }
                }
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Location": "https://upload.example.test/session/abc123"]
                )!
                return (resp, Data())
            }

            // 5. Resumable upload binary PUT
            if method == "PUT" && url.host == "upload.example.test" {
                let bytes = Self.readBody(of: req)
                state.lock.withLock { state.uploadedBytes = bytes }
                let done = Data("""
                {"id":"file_999","name":"Combined_Scan.pdf","mimeType":"application/pdf","webViewLink":"https://drive.google.com/file/d/file_999/view","size":"\(bytes.count)"}
                """.utf8)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, done)
            }

            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { MockDriveURLProtocol.handler = nil }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockDriveURLProtocol.self]
        let mockSession = URLSession(configuration: cfg)
        let client = GoogleDriveClient(session: mockSession, credentialStore: backend)

        // Listing folders triggers 401 -> automatic refresh -> succeeds and floats "PixmaBar Scans" directly after root
        let folders = try await client.listFolders()
        #expect(state.lock.withLock { state.refreshedCount } == 1)
        #expect(backend.loadTokenBundle()?.accessToken == "fresh-access-token")
        #expect(backend.loadTokenBundle()?.refreshToken == "valid-refresh-token")
        #expect(backend.loadTokenBundle()?.hasFullDriveScope == true)
        #expect(folders.map(\.name) == ["My Drive", "PixmaBar Scans", "Taxes"])

        // Hierarchical child-folder listing and folder search work cleanly
        let rootChildren = try await client.listChildFolders(in: "root")
        #expect(rootChildren.count == 2)
        let searchHits = try await client.searchFolders(matching: "Tax")
        #expect(searchHits.contains(where: { $0.name == "Taxes" }))

        // Creating a missing folder sends folder metadata and returns created folder
        let receipts = try await client.findOrCreateFolder(named: "Receipts")
        #expect(receipts.id == "f_receipts")
        #expect(state.lock.withLock { state.createdFolderName } == "Receipts")

        // Full Scan-to-Drive stitched multi-page PDF export + resumable upload
        let tmpPDF = FileManager.default.temporaryDirectory.appendingPathComponent("pixmabar_drive_test_\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tmpPDF) }
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: 120, height: 160, bitsPerComponent: 8, bytesPerRow: 480, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 0.9, green: 0.9, blue: 0.9, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 160))
        let cg = ctx.makeImage()!
        let jpegData = NSMutableData()
        let dest = CGImageDestinationCreateWithData(jpegData, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cg, nil)
        CGImageDestinationFinalize(dest)

        let p1 = ScannedPage(pageNumber: 1, rawJPEGData: jpegData as Data, dpi: 300, rotationDegrees: 90, postColorMode: .documentBW, filterIntensity: 3)
        let p2 = ScannedPage(pageNumber: 2, rawJPEGData: jpegData as Data, dpi: 300, postColorMode: .documentColor, filterIntensity: 4, contentScale: 0.75)
        try ScanImageProcessor.exportPages([p1, p2], format: .pdf, stitchAsSingleDocument: true, outputScale: 0.75, applyLiveZoom: true, to: tmpPDF)
        let pdfBytes = try Data(contentsOf: tmpPDF)
        #expect(pdfBytes.starts(with: Data("%PDF-".utf8)))

        let uploaded = try await client.uploadFile(
            data: pdfBytes,
            fileName: "Combined_Scan.pdf",
            mimeType: GoogleDriveClient.mimeType(for: .pdf),
            folderID: receipts.id
        )
        #expect(uploaded.fileID == "file_999")
        #expect(uploaded.name == "Combined_Scan.pdf")
        #expect(uploaded.webViewLink?.absoluteString == "https://drive.google.com/file/d/file_999/view")
        #expect(state.lock.withLock { state.uploadedParentID } == "f_receipts")
        #expect(state.lock.withLock { state.uploadedBytes } == pdfBytes)
    }

    @Test("KeychainStore.LocalVault enforces 0700/0600 POSIX permissions and round-trips multi-service secrets without macOS Keychain prompts")
    func testLocalCredentialVaultPermissionsAndRoundTrip() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pixmabar_vault_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let vaultFile = tmpDir.appendingPathComponent("credentials.json")
        let vault = KeychainStore.LocalVault(fileURL: vaultFile)

        // Initially empty
        #expect(vault.loadData(account: "oauth-tokens", service: "com.pixmabar.google-drive") == nil)

        // Save secrets across two distinct services/accounts
        let tokenBytes = Data("{\"access_token\":\"abc\",\"refresh_token\":\"xyz\"}".utf8)
        #expect(vault.saveData(tokenBytes, account: "oauth-tokens", service: "com.pixmabar.google-drive") == true)
        #expect(vault.savePassword("canon-secret", account: "192.168.68.73", service: KeychainStore.defaultService) == true)

        // Verify strict owner-only permissions (0700 dir, 0600 file)
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: tmpDir.path)
        let dirPerms = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(dirPerms == 0o700)

        let fileAttrs = try FileManager.default.attributesOfItem(atPath: vaultFile.path)
        let filePerms = (fileAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(filePerms == 0o600)

        // Reload via fresh instance (simulating app relaunch after rebuild with new cdhash)
        let reloaded = KeychainStore.LocalVault(fileURL: vaultFile)
        #expect(reloaded.loadData(account: "oauth-tokens", service: "com.pixmabar.google-drive") == tokenBytes)
        #expect(reloaded.loadPassword(account: "192.168.68.73", service: KeychainStore.defaultService) == "canon-secret")
        #expect(reloaded.loadData(account: "oauth-tokens", service: KeychainStore.defaultService) == nil)

        // Delete one entry without disturbing the other
        reloaded.deleteData(account: "oauth-tokens", service: "com.pixmabar.google-drive")
        #expect(reloaded.loadData(account: "oauth-tokens", service: "com.pixmabar.google-drive") == nil)
        #expect(reloaded.loadPassword(account: "192.168.68.73", service: KeychainStore.defaultService) == "canon-secret")
    }
}

@Suite("Timed Series Scan")
struct TimedScanSeriesTests {

    @Test("Config strictly clamps 10–60s interval, 2–99 scan count, count modes, and round-trips Codable")
    func testTimedScanConfigClampingAndCodable() throws {
        #expect(TimedScanSeriesConfig.clampInterval(-5) == 10)
        #expect(TimedScanSeriesConfig.clampInterval(9) == 10)
        #expect(TimedScanSeriesConfig.clampInterval(10) == 10)
        #expect(TimedScanSeriesConfig.clampInterval(37) == 37)
        #expect(TimedScanSeriesConfig.clampInterval(60) == 60)
        #expect(TimedScanSeriesConfig.clampInterval(120) == 60)

        #expect(TimedScanSeriesConfig.clampTotalScans(0) == 2)
        #expect(TimedScanSeriesConfig.clampTotalScans(1) == 2)
        #expect(TimedScanSeriesConfig.clampTotalScans(7) == 7)
        #expect(TimedScanSeriesConfig.clampTotalScans(99) == 99)
        #expect(TimedScanSeriesConfig.clampTotalScans(250) == 99)

        let fixedCfg = TimedScanSeriesConfig(
            enabled: true,
            intervalSeconds: 25,
            countMode: .fixed,
            totalScans: 4,
            delayBeforeFirstScan: true,
            playSoundCues: false
        )
        #expect(fixedCfg.effectiveTargetScans == 4)
        #expect(fixedCfg.shouldContinue(afterCompletedScans: 0) == true)
        #expect(fixedCfg.shouldContinue(afterCompletedScans: 3) == true)
        #expect(fixedCfg.shouldContinue(afterCompletedScans: 4) == false)
        #expect(fixedCfg.shortActionTitle == "Start 4× Series (25s)")

        let data = try JSONEncoder().encode(fixedCfg)
        let decoded = try JSONDecoder().decode(TimedScanSeriesConfig.self, from: data)
        #expect(decoded == fixedCfg)

        let continuousCfg = TimedScanSeriesConfig(
            enabled: true,
            intervalSeconds: 60,
            countMode: .untilStopped,
            totalScans: 5,
            delayBeforeFirstScan: false,
            playSoundCues: true
        )
        #expect(continuousCfg.effectiveTargetScans == nil)
        #expect(continuousCfg.shouldContinue(afterCompletedScans: 100) == true)
        #expect(continuousCfg.shortActionTitle == "Start Series (60s)")
    }

    @Test("Fixed-count timed series runs through countdown, +10s extension, pause/resume, and finishes at exact target")
    func testFixedSeriesLifecycle() {
        let cfg = TimedScanSeriesConfig(
            enabled: true,
            intervalSeconds: 12,
            countMode: .fixed,
            totalScans: 3,
            delayBeforeFirstScan: false,
            playSoundCues: true
        )
        var state = TimedScanSeriesState()
        state.begin(config: cfg)

        // Immediate scan #1
        #expect(state.isActive == true)
        #expect(state.phase == .scanning)
        #expect(state.scanStepBadge == "Scan 1 of 3")
        #expect(state.isOnFinalScan == false)

        // Scan #1 completes -> 12s countdown for Scan #2
        #expect(state.markScanSucceeded(pagesAcquired: 1) == true)
        #expect(state.phase == .countingDown)
        #expect(state.completedScans == 1)
        #expect(state.totalPagesAcquired == 1)
        #expect(state.remainingSeconds == 12)
        #expect(state.scanStepBadge == "Scan 2 of 3")
        #expect(state.countdownElapsedFraction == 0.0)

        // Tick 2 seconds down -> 10s left, then pause & resume preserves exact remaining seconds
        #expect(state.tickSecond() == false)
        #expect(state.tickSecond() == false)
        #expect(state.remainingSeconds == 10)
        state.pause()
        #expect(state.phase == .paused)
        #expect(state.tickSecond() == false)
        #expect(state.remainingSeconds == 10)
        state.resume()
        #expect(state.phase == .countingDown)
        #expect(state.remainingSeconds == 10)

        // Tick down remaining 10 seconds -> last tick signals scan ready
        for _ in 0..<9 {
            #expect(state.tickSecond() == false)
        }
        #expect(state.remainingSeconds == 1)
        #expect(state.tickSecond() == true)
        #expect(state.remainingSeconds == 0)

        // Scan #2 starts and completes -> countdown for final Scan #3
        state.markScanStarted()
        #expect(state.phase == .scanning)
        #expect(state.markScanSucceeded(pagesAcquired: 1) == true)
        #expect(state.scanStepBadge == "Scan 3 of 3")
        #expect(state.isOnFinalScan == true)

        // Extending countdown past 60s updates total denominator and formats as m:ss
        state.extendCountdown(by: 55)
        #expect(state.remainingSeconds == 67)
        #expect(state.currentWaitTotalSeconds == 67)
        #expect(state.formattedCountdown == "1:07")

        // Final Scan #3 completes -> returns false and cleanly transitions to .idle
        state.markScanStarted()
        #expect(state.markScanSucceeded(pagesAcquired: 1) == false)
        #expect(state.phase == .idle)
        #expect(state.isActive == false)
        #expect(state.completedScans == 3)
        #expect(state.totalPagesAcquired == 3)
    }

    @Test("Delayed-first series, error pause/recovery, and live mid-series config edits work cleanly")
    func testDelayedStartErrorRecoveryAndLiveEdits() {
        var cfg = TimedScanSeriesConfig(
            enabled: true,
            intervalSeconds: 10,
            countMode: .fixed,
            totalScans: 2,
            delayBeforeFirstScan: true,
            playSoundCues: true
        )
        var state = TimedScanSeriesState()
        state.begin(config: cfg)

        // Starts in countdown waiting for Page 1
        #expect(state.phase == .countingDown)
        #expect(state.remainingSeconds == 10)
        #expect(state.countdownHeadline.contains("Place Page 1"))

        // Error during scan pauses cleanly instead of discarding progress
        state.markScanStarted()
        state.markScanFailed(message: "Scanner busy")
        #expect(state.phase == .paused)
        #expect(state.lastError == "Scanner busy")
        #expect(state.countdownHeadline.contains("Error"))

        // Resuming clears error and restores countdown
        state.resume()
        #expect(state.phase == .countingDown)
        #expect(state.lastError == nil)

        // Succeeds Scan 1 and Scan 2 after raising totalScans live from 2 -> 4 and interval 10s -> 35s
        state.markScanStarted()
        #expect(state.markScanSucceeded(pagesAcquired: 1) == true)

        cfg.totalScans = 4
        cfg.intervalSeconds = 35
        #expect(state.syncLiveConfig(cfg) == true)
        #expect(state.scanStepBadge == "Scan 2 of 4")

        state.markScanStarted()
        #expect(state.markScanSucceeded(pagesAcquired: 1) == true)
        #expect(state.remainingSeconds == 35)
        #expect(state.completedScans == 2)

        // Lowering totalScans down to already-completed count (2) while counting down ends series cleanly
        cfg.totalScans = 2
        #expect(state.syncLiveConfig(cfg) == false)
        #expect(state.phase == .idle)
    }
}

@Suite("Custom Page Selection & Random Sequence Printing")
struct PrintPageSelectionTests {
    private static func makeColoredMultiPagePDF(colors: [(r: UInt8, g: UInt8, b: UInt8)]) throws -> URL {
        let tmpPDF = FileManager.default.temporaryDirectory
            .appendingPathComponent("pixmabar_multipage_\(UUID().uuidString).pdf")
        var mediaBox = CGRect(x: 0, y: 0, width: 288, height: 432) // 4x6 in points
        guard let consumer = CGDataConsumer(url: tmpPDF as CFURL),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw RasterizerError.failedToLoadDocument("Could not create multi-page PDF context")
        }
        for c in colors {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(
                red: CGFloat(c.r) / 255.0,
                green: CGFloat(c.g) / 255.0,
                blue: CGFloat(c.b) / 255.0,
                alpha: 1.0
            )
            ctx.fill(mediaBox)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return tmpPDF
    }

    private static func makeSingleColorJPEG(r: UInt8, g: UInt8, b: UInt8, width: Int = 64, height: Int = 64) throws -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw RasterizerError.failedToLoadDocument("Could not allocate test CGContext")
        }
        ctx.setFillColor(red: CGFloat(r) / 255.0, green: CGFloat(g) / 255.0, blue: CGFloat(b) / 255.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let cg = ctx.makeImage() else {
            throw RasterizerError.failedToLoadDocument("Could not create test CGImage")
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw RasterizerError.failedToLoadDocument("Could not create JPEG destination")
        }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw RasterizerError.failedToLoadDocument("Could not finalize JPEG")
        }
        return out as Data
    }

    private static func centerRGB(of page: URFRasterEncoder.DecodedPage) -> (r: UInt8, g: UInt8, b: UInt8) {
        let x = page.width / 2
        let y = page.height / 2
        let idx = (y * page.width + x) * 3
        return (page.pixels[idx], page.pixels[idx + 1], page.pixels[idx + 2])
    }

    private static func matches(_ actual: (r: UInt8, g: UInt8, b: UInt8), _ expected: (r: UInt8, g: UInt8, b: UInt8), tolerance: Int = 6) -> Bool {
        abs(Int(actual.r) - Int(expected.r)) <= tolerance &&
        abs(Int(actual.g) - Int(expected.g)) <= tolerance &&
        abs(Int(actual.b) - Int(expected.b)) <= tolerance
    }

    @Test("All, Odd pages only, and Even pages only resolve accurately including 1-page edge case")
    func testStandardPageSelectionModes() throws {
        var settings = PrintJobSettings()
        #expect(settings.pageSelectionMode == .all)
        #expect(try settings.resolvedPages(totalPages: 5).oneBasedPages == [1, 2, 3, 4, 5])
        #expect(try settings.resolvedPages(totalPages: 1).oneBasedPages == [1])

        settings.pageSelectionMode = .odd
        #expect(try settings.resolvedPages(totalPages: 5).oneBasedPages == [1, 3, 5])
        #expect(try settings.resolvedPages(totalPages: 6).oneBasedPages == [1, 3, 5])
        #expect(try settings.resolvedPages(totalPages: 1).oneBasedPages == [1])

        settings.pageSelectionMode = .even
        #expect(try settings.resolvedPages(totalPages: 5).oneBasedPages == [2, 4])
        #expect(try settings.resolvedPages(totalPages: 6).oneBasedPages == [2, 4, 6])

        #expect(throws: PrintPageSelectionError.noMatchingPagesInMode(mode: .even, totalPages: 1)) {
            try settings.resolvedPages(totalPages: 1)
        }
        #expect(settings.pageSelectionError(totalPages: 1)?.localizedDescription.contains("no even pages") == true)
    }

    @Test("Custom parser handles Chrome ranges, random order, reversed ranges, duplicates, whitespace, and en-dashes")
    func testCustomPageSequenceParsing() throws {
        #expect(try PrintPageSelectionParser.parse("1-5, 8, 11-13", totalPages: 15).oneBasedPages == [1, 2, 3, 4, 5, 8, 11, 12, 13])
        #expect(try PrintPageSelectionParser.parse("7, 2, 4-5, 1", totalPages: 10).oneBasedPages == [7, 2, 4, 5, 1])
        #expect(try PrintPageSelectionParser.parse("5-3", totalPages: 10).oneBasedPages == [5, 4, 3])
        #expect(try PrintPageSelectionParser.parse(" 10 - 8 ,  1 , 3–5 , 2 ", totalPages: 10).oneBasedPages == [10, 9, 8, 1, 3, 4, 5, 2])
        #expect(try PrintPageSelectionParser.parse("2, 1, 2", totalPages: 3).oneBasedPages == [2, 1, 2])
        #expect(try PrintPageSelectionParser.parse("2, 1, 2", totalPages: 3).containsDuplicates == true)
        #expect(try PrintPageSelectionParser.parse("4-4", totalPages: 6).oneBasedPages == [4])

        // Verify reversePageOrder transformation preserves exact reversed user sequence
        let randomSeq = try PrintPageSelectionParser.parse("7, 2, 4-5, 1", totalPages: 10)
        #expect(randomSeq.printOrderPages(reverse: false) == [7, 2, 4, 5, 1])
        #expect(randomSeq.printOrderPages(reverse: true) == [1, 5, 4, 2, 7])
        #expect(randomSeq.printOrderIndices(reverse: true) == [0, 4, 3, 1, 6])

        let single = try PrintPageSelectionParser.parse("4", totalPages: 10)
        #expect(single.printOrderPages(reverse: true) == [4])
    }

    @Test("Custom parser rejects empty input, bad commas, malformed ranges, zero, out-of-bounds, and runaway expansions")
    func testCustomPageSelectionValidationErrors() {
        #expect(throws: PrintPageSelectionError.emptyCustomInput) {
            try PrintPageSelectionParser.parse("", totalPages: 10)
        }
        #expect(throws: PrintPageSelectionError.emptyCustomInput) {
            try PrintPageSelectionParser.parse("   \t\n ", totalPages: 10)
        }
        #expect(throws: PrintPageSelectionError.emptySegment) {
            try PrintPageSelectionParser.parse("1, 3,", totalPages: 10)
        }
        #expect(throws: PrintPageSelectionError.emptySegment) {
            try PrintPageSelectionParser.parse("1, , 3", totalPages: 10)
        }
        #expect(throws: PrintPageSelectionError.invalidSyntax("-3")) {
            try PrintPageSelectionParser.parse("-3", totalPages: 10)
        }
        #expect(throws: PrintPageSelectionError.invalidSyntax("3-")) {
            try PrintPageSelectionParser.parse("3-", totalPages: 10)
        }
        #expect(throws: PrintPageSelectionError.invalidSyntax("1--3")) {
            try PrintPageSelectionParser.parse("1--3", totalPages: 10)
        }
        #expect(throws: PrintPageSelectionError.invalidSyntax("1-3-5")) {
            try PrintPageSelectionParser.parse("1-3-5", totalPages: 10)
        }
        #expect(throws: PrintPageSelectionError.invalidSyntax("abc")) {
            try PrintPageSelectionParser.parse("abc", totalPages: 10)
        }
        #expect(throws: PrintPageSelectionError.invalidSyntax("2.5")) {
            try PrintPageSelectionParser.parse("2.5", totalPages: 10)
        }
        #expect(throws: PrintPageSelectionError.outOfBounds(page: 0, maxPage: 10)) {
            try PrintPageSelectionParser.parse("0", totalPages: 10)
        }
        #expect(throws: PrintPageSelectionError.outOfBounds(page: 12, maxPage: 10)) {
            try PrintPageSelectionParser.parse("1-5, 12", totalPages: 10)
        }
        #expect(throws: PrintPageSelectionError.outOfBounds(page: 11, maxPage: 10)) {
            try PrintPageSelectionParser.parse("2-11", totalPages: 10)
        }
        #expect(throws: PrintPageSelectionError.tooManySelectedPages(limit: 500)) {
            let excessive = Array(repeating: "1-100", count: 6).joined(separator: ", ")
            _ = try PrintPageSelectionParser.parse(excessive, totalPages: 100)
        }
    }

    @Test("Compact sequence formatter, legacy range fallback, and PrintJobSettings Codable round-trip")
    func testFormattingLegacyRangeAndCodable() throws {
        #expect(ResolvedPrintPages.formatCompact([1, 2, 3, 4, 5, 8, 11, 12, 13]) == "1-5, 8, 11-13")
        #expect(ResolvedPrintPages.formatCompact([7, 2, 5, 4, 3, 1]) == "7, 2, 5-3, 1")
        #expect(ResolvedPrintPages.formatCompact([1, 2, 3, 5, 7, 9], maxItems: 2) == "1-3, 5, …")
        #expect(ResolvedPrintPages.formatCompact([]) == "—")

        var legacy = PrintJobSettings()
        legacy.pageRangeStart = 2
        legacy.pageRangeEnd = 4
        #expect(try legacy.resolvedPages(totalPages: 6).oneBasedPages == [2, 3, 4])

        var custom = PrintJobSettings()
        custom.pageSelectionMode = .custom
        custom.customPageRange = "7, 2, 4-5, 1"
        custom.reversePageOrder = false
        let data = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(PrintJobSettings.self, from: data)
        #expect(decoded == custom)
    }

    @Test("DocumentRasterizer emits exact page counts and pixel order for Odd, Even, Custom random, reversed ranges, and duplicates")
    func testDocumentRasterizerCustomSequences() throws {
        let palette: [(r: UInt8, g: UInt8, b: UInt8)] = [
            (230, 30, 30),    // Page 1: Red
            (30, 190, 40),    // Page 2: Green
            (30, 70, 230),    // Page 3: Blue
            (240, 220, 20),   // Page 4: Yellow
            (20, 210, 220),   // Page 5: Cyan
            (215, 40, 205),   // Page 6: Magenta
        ]
        let tmpPDF = try Self.makeColoredMultiPagePDF(colors: palette)
        defer { try? FileManager.default.removeItem(at: tmpPDF) }
        let source = PrintDocumentSource.pdf(tmpPDF)
        #expect(DocumentRasterizer.pageCount(for: source) == 6)

        func verify(mode: PrintPageSelectionMode, custom: String = "", reverse: Bool, expectedOneBased: [Int]) throws {
            var s = PrintJobSettings()
            s.mediaSize = .photo4x6
            s.borderless = true
            s.colorMode = .color
            s.reversePageOrder = reverse
            s.pageSelectionMode = mode
            s.customPageRange = custom

            let payload = try DocumentRasterizer.buildPrintPayload(source: source, settings: s)
            let expectedOrder = (reverse && expectedOneBased.count > 1) ? Array(expectedOneBased.reversed()) : expectedOneBased
            #expect(payload.mimeType == "image/urf")
            #expect(payload.pageCount == expectedOrder.count)
            #expect(payload.selectedPages == expectedOneBased)
            #expect(payload.printOrderPages == expectedOrder)

            let decoded = try URFRasterEncoder.decode(payload.data)
            #expect(decoded.count == expectedOrder.count)
            for (idx, pageNum) in expectedOrder.enumerated() {
                let rgb = Self.centerRGB(of: decoded[idx])
                #expect(Self.matches(rgb, palette[pageNum - 1]), "Expected page \(pageNum) RGB \(palette[pageNum - 1]), got \(rgb) at output index \(idx)")
            }
        }

        try verify(mode: .odd, reverse: false, expectedOneBased: [1, 3, 5])
        try verify(mode: .even, reverse: false, expectedOneBased: [2, 4, 6])
        try verify(mode: .custom, custom: "6, 2, 4-5, 1", reverse: false, expectedOneBased: [6, 2, 4, 5, 1])
        try verify(mode: .custom, custom: "6, 2, 4-5, 1", reverse: true, expectedOneBased: [6, 2, 4, 5, 1])
        try verify(mode: .custom, custom: "5-3", reverse: false, expectedOneBased: [5, 4, 3])
        try verify(mode: .custom, custom: "2, 1, 2", reverse: false, expectedOneBased: [2, 1, 2])

        // Out-of-bounds custom selection must throw RasterizerError.invalidPageSelection
        var bad = PrintJobSettings()
        bad.pageSelectionMode = .custom
        bad.customPageRange = "1, 9"
        #expect(throws: RasterizerError.self) {
            try DocumentRasterizer.buildPrintPayload(source: source, settings: bad)
        }
    }

    @Test("Direct JPEG passthrough validates page selection before bypassing rasterizer")
    func testDirectJPEGPassthroughHonorsPageSelectionValidation() throws {
        let jpeg = try Self.makeSingleColorJPEG(r: 20, g: 120, b: 220)
        let source = PrintDocumentSource.rawImageData(jpeg, suggestedName: "single.jpg")

        var evenSettings = PrintJobSettings()
        evenSettings.rasterFormat = .directJPEG
        evenSettings.pageSelectionMode = .even
        #expect(throws: RasterizerError.self) {
            try DocumentRasterizer.buildPrintPayload(source: source, settings: evenSettings)
        }

        var oobSettings = PrintJobSettings()
        oobSettings.rasterFormat = .directJPEG
        oobSettings.pageSelectionMode = .custom
        oobSettings.customPageRange = "2"
        #expect(throws: RasterizerError.self) {
            try DocumentRasterizer.buildPrintPayload(source: source, settings: oobSettings)
        }

        var okSettings = PrintJobSettings()
        okSettings.rasterFormat = .directJPEG
        okSettings.pageSelectionMode = .custom
        okSettings.customPageRange = "1"
        let payload = try DocumentRasterizer.buildPrintPayload(source: source, settings: okSettings)
        #expect(payload.mimeType == "image/jpeg")
        #expect(payload.pageCount == 1)
        #expect(payload.selectedPages == [1])
        #expect(payload.printOrderPages == [1])
    }
}
