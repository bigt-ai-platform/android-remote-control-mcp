import Contacts
import Foundation

@MainActor
final class ContactsTools {
    private let store = CNContactStore()

    private func requestAccess() async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            store.requestAccess(for: .contacts) { granted, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: granted)
                }
            }
        }
    }

    func search(query: String?, limit: Int) async throws -> [JSONObject] {
        let granted = try await requestAccess()
        guard granted else {
            throw StaticToolError("Contacts permission denied")
        }
        let keys: [CNKeyDescriptor] = [
            CNContactIdentifierKey as CNKeyDescriptor,
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactMiddleNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
        ]
        let request = CNContactFetchRequest(keysToFetch: keys)
        request.sortOrder = .givenName
        let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            request.predicate = CNContact.predicateForContacts(matchingName: trimmed)
        }

        var contacts: [JSONObject] = []
        try store.enumerateContacts(with: request) { contact, stop in
            let name = [contact.givenName, contact.middleName, contact.familyName]
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            let phones = contact.phoneNumbers.map { item -> JSONObject in
                [
                    "label": CNLabeledValue<NSString>.localizedString(forLabel: item.label ?? ""),
                    "number": item.value.stringValue,
                ]
            }
            let emails = contact.emailAddresses.map { item -> JSONObject in
                [
                    "label": CNLabeledValue<NSString>.localizedString(forLabel: item.label ?? ""),
                    "address": String(item.value),
                ]
            }
            contacts.append([
                "id": contact.identifier,
                "name": name,
                "organization": contact.organizationName,
                "phones": phones,
                "emails": emails,
            ])
            if contacts.count >= limit {
                stop.pointee = true
            }
        }
        return contacts
    }
}
