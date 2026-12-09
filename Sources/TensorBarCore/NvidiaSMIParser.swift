import Foundation

public enum NvidiaSMIParserError: Error, LocalizedError, Equatable, Sendable {
    case emptyOutput
    case noValidGPULines

    public var errorDescription: String? {
        switch self {
        case .emptyOutput:
            return "nvidia-smi 未返回任何数据"
        case .noValidGPULines:
            return "无法解析 nvidia-smi 输出"
        }
    }
}

public enum NvidiaSMIParser {
    public static let queryCommand =
        "nvidia-smi --query-gpu=index,uuid,name,utilization.gpu,memory.used,memory.total,temperature.gpu,power.draw,power.limit --format=csv,noheader,nounits"

    public static func parse(_ output: String) throws -> [GPUInfo] {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NvidiaSMIParserError.emptyOutput
        }

        let lines = trimmed.components(separatedBy: .newlines)
        var gpus: [GPUInfo] = []

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            let columns = line.split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

            let hasUUID = columns.count >= 6 && isGPUUUID(columns[1])
            let offset = hasUUID ? 1 : 0

            // Device identity (index, optional UUID, name) is required so the card is never
            // dropped; utilization/memory readings may legitimately be N/A on some GPUs.
            guard columns.count >= 3 + offset,
                  let index = Int(columns[0]),
                  !columns[1 + offset].isEmpty
            else {
                continue
            }

            let uuid = hasUUID ? columns[1] : nil
            let utilization = parseOptionalInt(columns[2 + offset])
            let memUsed = columns.count > 3 + offset ? parseOptionalInt(columns[3 + offset]) : nil
            let memTotal = columns.count > 4 + offset ? parseOptionalInt(columns[4 + offset]) : nil
            let temp = columns.count > 5 + offset ? parseOptionalInt(columns[5 + offset]) : nil
            let powerDraw = columns.count > 6 + offset ? parseOptionalDouble(columns[6 + offset]) : nil
            let powerLimit = columns.count > 7 + offset ? parseOptionalDouble(columns[7 + offset]) : nil

            gpus.append(
                GPUInfo(
                    index: index,
                    uuid: uuid,
                    name: columns[1 + offset],
                    utilizationPercent: utilization,
                    memoryUsedMiB: memUsed,
                    memoryTotalMiB: memTotal,
                    temperatureC: temp,
                    powerDrawW: powerDraw,
                    powerLimitW: powerLimit
                )
            )
        }

        guard !gpus.isEmpty else {
            throw NvidiaSMIParserError.noValidGPULines
        }

        return gpus.sorted { $0.index < $1.index }
    }

    private static func isGPUUUID(_ value: String) -> Bool {
        value.hasPrefix("GPU-") || value.hasPrefix("MIG-")
    }

    private static func parseOptionalInt(_ value: String) -> Int? {
        if isNotAvailable(value) { return nil }
        if let intVal = Int(value) { return intVal }
        if let doubleVal = Double(value) { return Int(doubleVal.rounded()) }
        return nil
    }

    private static func parseOptionalDouble(_ value: String) -> Double? {
        if isNotAvailable(value) { return nil }
        return Double(value)
    }

    private static func isNotAvailable(_ value: String) -> Bool {
        let lower = value.lowercased()
        return lower.isEmpty || lower.contains("n/a") || lower.contains("not supported")
    }
}
