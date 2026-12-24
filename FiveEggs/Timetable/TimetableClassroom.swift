import Foundation
import WUSTFoundation

enum TimetableClassroom {
    static func resolvedName(_ input: String?) -> String? {
        guard let value = academicText(input) else { return nil }
        return name(fromCode: value) ?? value
    }

    static func name(fromCode code: String) -> String? {
        if let name = ClassroomConverter.name(fromCode: code) { return name }

        // A zero zone digit denotes a room without a named zone.
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.wholeMatch(of: #/([1-9][0-9]?)0([0-9]{3}(?:\([^()\r\n]+\)|（[^（）\r\n]+）)?)/#),
              let name = ClassroomConverter.name(fromCode: "\(match.1)1\(match.2)"),
              let zone = name.range(of: "楼一区") else { return nil }

        return name.replacingCharacters(in: zone, with: "楼")
    }

    static func code(fromName name: String) -> String? {
        if let code = ClassroomConverter.code(fromName: name) { return code }

        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.wholeMatch(of: #/(教[0-9一二三四五六七八九十]+楼)([0-9]{3}(?:\([^()\r\n]+\)|（[^（）\r\n]+）)?)/#),
              let code = ClassroomConverter.code(fromName: "\(match.1)一区\(match.2)") else { return nil }

        return code.dropLast(match.2.count + 1) + "0" + match.2
    }
}
