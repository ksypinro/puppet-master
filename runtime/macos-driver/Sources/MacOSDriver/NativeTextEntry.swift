import Foundation

struct NativeTextEditPlan: Equatable, Sendable {
    let expectedCurrent: String
    let expectedSelectionStart: Int
    let expectedSelectionLength: Int
    let replacement: String
    let expectedResult: String
    let resultingSelectionStart: Int
    let mechanism: NativeTextMechanism
}

enum NativeTextEntryError: Error, Equatable {
    case unsupportedMechanism, staleText, staleSelection, invalidUnicodeBoundary, overflow
}

enum NativeTextEntryPlanner {
    static func validUTF16Boundary(_ offset: Int, in text: String) -> Bool {
        let units = Array(text.utf16)
        guard offset >= 0, offset <= units.count else { return false }
        if offset == 0 || offset == units.count { return true }
        return !((0xD800...0xDBFF).contains(units[offset - 1]) && (0xDC00...0xDFFF).contains(units[offset]))
    }

    static func plan(action: NativeActionPayload) throws -> NativeTextEditPlan {
        guard action.kind == .insert || action.kind == .append,
              let spec = action.text, spec.mode == (action.kind == .insert ? .insert : .append),
              let baseline = spec.expectedCurrent else { throw NativeTextEntryError.staleText }
        guard spec.mechanism == .selectedText else { throw NativeTextEntryError.unsupportedMechanism }
        guard baseline.utf8.count <= 102_400, spec.text.utf8.count <= 102_400 else { throw NativeTextEntryError.overflow }
        let range: NSRange
        if action.kind == .insert {
            guard let start = action.rangeStart, let length = action.rangeLength,
                  start >= 0, length >= 0, start <= baseline.utf16.count,
                  length <= baseline.utf16.count - start else { throw NativeTextEntryError.staleSelection }
            range = NSRange(location: start, length: length)
        } else {
            range = NSRange(location: baseline.utf16.count, length: 0)
        }
        guard validUTF16Boundary(range.location, in: baseline), validUTF16Boundary(range.location + range.length, in: baseline),
              let swiftRange = Range(range, in: baseline) else { throw NativeTextEntryError.invalidUnicodeBoundary }
        let result = baseline.replacingCharacters(in: swiftRange, with: spec.text)
        guard result.utf8.count <= 102_400 else { throw NativeTextEntryError.overflow }
        let (caret, overflow) = range.location.addingReportingOverflow(spec.text.utf16.count)
        guard !overflow else { throw NativeTextEntryError.overflow }
        return NativeTextEditPlan(expectedCurrent: baseline, expectedSelectionStart: range.location,
            expectedSelectionLength: range.length, replacement: spec.text, expectedResult: result,
            resultingSelectionStart: caret, mechanism: spec.mechanism)
    }
}
