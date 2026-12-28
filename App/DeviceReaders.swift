import Foundation
import HealthKit
import ImageIO
import NightCore
import Vision

struct WatchReader {
    private let store = HKHealthStore()
    private static let quantities: [(HKQuantityTypeIdentifier, Metric, HKUnit)] = [
        (.heartRate, .heart, .count().unitDivided(by: .minute())),
        (.heartRateVariabilitySDNN, .hrv, .secondUnit(with: .milli)),
        (.respiratoryRate, .respiratory, .count().unitDivided(by: .minute())),
        (.oxygenSaturation, .oxygen, .percent()),
        (.appleSleepingWristTemperature, .wrist, .degreeFahrenheit()),
        (.stepCount, .steps, .count()), (.flightsClimbed, .flights, .count()),
    ]
    // Only category and quantity types belong in this permission request.
    // HealthKit raises NSInvalidArgumentException for medication and dose types here.
    static var standardReadTypes: [HKSampleType] {
        var types: [HKSampleType] = [HKCategoryType(.sleepAnalysis), HKCategoryType(.highHeartRateEvent)]
        types += quantities.map { HKQuantityType($0.0) }
        return types.filter { !$0.requiresPerObjectAuthorization() }
    }

    #if compiler(>=6.2)
        @available(iOS 26.0, *)
        func chooseMedications() async throws {
            guard HKHealthStore.isHealthDataAvailable() else {
                throw Problem("HealthKit is unavailable on this device.")
            }
            // Selecting a medication also authorizes its doses. Never ask for dose permission separately.
            try await store.requestPerObjectReadAuthorization(
                for: HKObjectType.userAnnotatedMedicationType(), predicate: nil)
        }
    #endif

    private func fetch(_ type: HKSampleType, interval: DateInterval) async throws -> [HKSample] {
        let predicate = HKQuery.predicateForSamples(withStart: interval.start, end: interval.end, options: [])
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: nil
            ) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: samples ?? [])
                }
            }
            store.execute(query)
        }
    }
    func read(_ key: String) async throws -> Batch {
        guard HKHealthStore.isHealthDataAvailable() else { throw Problem("HealthKit is unavailable on this device.") }
        let window = Pacific.window(key)
        let sleep = HKCategoryType(.sleepAnalysis)
        let alert = HKCategoryType(.highHeartRateEvent)
        let standard = Self.standardReadTypes
        try await store.requestAuthorization(toShare: [], read: Set<HKObjectType>(standard))
        var queryTypes = standard
        var batch = Batch()
        #if compiler(>=6.2)
            var medications = [AnyHashable: String]()
            if #available(iOS 26.0, *) {
                do {
                    let request = HKUserAnnotatedMedicationQueryDescriptor(predicate: nil, limit: nil)
                    for med in try await request.result(for: store) {
                        medications[med.medication.identifier] = med.nickname ?? med.medication.displayText
                    }
                    // This is a query only for medications the person has already shared.
                    if !medications.isEmpty { queryTypes.append(HKObjectType.medicationDoseEventType()) }
                } catch { batch.warnings.append("Medication names · " + error.localizedDescription) }
            }
        #endif
        for type in queryTypes {
            do {
                for sample in try await fetch(type, interval: window) {
                    let start = sample.startDate
                    let end = sample.endDate
                    let revision = sample.sourceRevision
                    let device = [revision.source.name, sample.device?.model, revision.productType].compactMap { $0 }
                        .joined(separator: " · ")
                    if type == sleep, let item = sample as? HKCategorySample {
                        if let r = HealthMapper.stage(item.value, from: start, to: end, device: device) {
                            batch.rows.append(r)
                        }
                    } else if type == alert {
                        batch.rows.append(
                            Reading(.highHeart, start, "Health · " + device, "High heart rate event", end: end))
                    } else if let qty = sample as? HKQuantitySample,
                        let (_, k, unit) = Self.quantities.first(where: { $0.0.rawValue == type.identifier })
                    {
                        guard qty.quantity.is(compatibleWith: unit) else {
                            batch.warnings.append("Skipped an incompatible unit for " + type.identifier)
                            continue
                        }
                        batch.rows.append(
                            HealthMapper.quantity(
                                k, from: start, to: end, device: device, label: type.identifier,
                                value: qty.quantity.doubleValue(for: unit)))
                    }
                    #if compiler(>=6.2)
                        if #available(iOS 26.0, *), let dose = sample as? HKMedicationDoseEvent,
                            dose.logStatus == .taken
                        {
                            let name = medications[dose.medicationConceptIdentifier] ?? "Medication"
                            let amount = dose.doseQuantity.map { String($0) + " " + dose.unit.unitString } ?? ""
                            batch.rows.append(
                                Reading(.dose, start, "Health · " + device, "Taken · " + name + " " + amount))
                        }
                    #endif
                }
            } catch { batch.warnings.append(type.identifier + " · " + error.localizedDescription) }
        }
        if batch.rows.isEmpty {
            batch.warnings.append("No readable Health samples for this night. Check sync and read permissions.")
        }
        return batch
    }
}

enum Screenshot {
    static func recognize(_ data: Data) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = false
        request.customWords = ["myAir", "apnea", "Obstructive", "Central", "Duration"]
        let handler = VNImageRequestHandler(data: data, options: [:])
        try handler.perform([request])
        let observations = (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        var lines = [[VNRecognizedTextObservation]]()
        for item in observations {
            if let prev = lines.last?.first,
                abs(prev.boundingBox.midY - item.boundingBox.midY) < item.boundingBox.height * 0.6
            {
                lines[lines.count - 1].append(item)
            } else {
                lines.append([item])
            }
        }
        return lines.map { row in
            row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }.compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: " ")
        }.joined(separator: "\n")
    }
}
