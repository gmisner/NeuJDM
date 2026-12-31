import Foundation

/// Collects the direct text fields of each `<service>` child of the root.
/// External entities stay off and documents that declare entities are refused.
final class ServiceListParser: NSObject, XMLParserDelegate {
    struct Element {
        var values: [String: String] = [:]
        var problems: Set<ReviewReason> = []
    }

    /// The elements this code reads. Others, such as `media`, may repeat or nest.
    private static let fields: Set<String> = [
        "category", "unique_service_id", "service_code", "serial_number",
        "service_type", "avionics", "coverage_desc", "version", "display_version",
        "version_start_date", "version_end_date",
        "next_version_start_date", "next_version_avail_date",
        "oracle_aircraft_manufacturer", "oracle_aircraft_model", "oracle_aircraft_tail_number",
    ]

    private var depth = 0
    private var services: [Element] = []
    private var current: Element?
    private var field: String?
    private var text = ""
    private var responseCodes: [String] = []

    static func services(in data: Data) throws(DiscoveryError) -> [Element] {
        let delegate = ServiceListParser()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse() else { throw .unreadableResponse }
        guard delegate.responseCodes == ["0x0"] else { throw .providerError }
        return delegate.services
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        depth += 1
        switch depth {
        case 2 where elementName == "service":
            current = Element()
        case 2 where elementName == "response_code":
            field = elementName
            text = ""
        case 3 where current != nil && Self.fields.contains(elementName):
            field = elementName
            text = ""
        default:
            // Markup inside a field being read.
            if let field { current?.problems.insert(.invalidField(field)) }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if field != nil { text.append(string) }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard field != nil else { return }
        guard let string = String(data: CDATABlock, encoding: .utf8) else { return parser.abortParsing() }
        text.append(string)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if depth == 2, field == "response_code" {
            responseCodes.append(value)
            field = nil
        } else if depth == 3, let name = field {
            if current?.values.updateValue(value, forKey: name) != nil {
                current?.problems.insert(.repeatedField(name))
            }
            field = nil
        } else if depth == 2, let service = current {
            services.append(service)
            current = nil
        }
        depth -= 1
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        parser.abortParsing()
    }

    func parser(
        _ parser: XMLParser,
        foundExternalEntityDeclarationWithName name: String,
        publicID: String?,
        systemID: String?
    ) {
        parser.abortParsing()
    }
}
