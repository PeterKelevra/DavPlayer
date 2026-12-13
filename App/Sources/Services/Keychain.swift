import Foundation
import Security

/// Guarda las contraseñas WebDAV en el llavero de iOS (nunca en ficheros).
enum Keychain {
    private static let service = "DavPlayer.webdav"

    /// Devuelve true si se guardó correctamente.
    @discardableResult
    static func set(_ value: String, for account: String) -> Bool {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(add as CFDictionary, nil)
        if status != errSecSuccess {
            print("Keychain: no se pudo guardar (OSStatus \(status))")
        }
        return status == errSecSuccess
    }

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ account: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
    }
}

/// Contraseñas de los servidores: Llavero como almacén principal + copia de respaldo en un
/// fichero privado de la app.
///
/// Por qué la copia: un elemento del Llavero queda ligado a la firma de la app que lo guardó.
/// Si la app se reinstala firmada de otra forma (p. ej. iloader → SideStore), deja de poder
/// leerlo, aunque el resto de datos de la app se conserve. La copia permite recuperarla sola.
/// El fichero usa la protección de datos de iOS (cifrado hasta el primer desbloqueo tras
/// encender) y se excluye de las copias de seguridad.
enum Credentials {
    private static let fileURL = Persistence.directory.appendingPathComponent("credenciales.json")

    static func set(_ password: String, for account: String) -> Bool {
        let saved = Keychain.set(password, for: account)
        var backup = loadBackup()
        backup[account] = password
        writeBackup(backup)
        return saved && Keychain.get(account) == password
    }

    static func get(_ account: String) -> String? {
        if let value = Keychain.get(account), !value.isEmpty { return value }
        // El Llavero no la tiene (cambio de firma): recuperarla de la copia y volver a guardarla.
        guard let value = loadBackup()[account], !value.isEmpty else { return nil }
        Keychain.set(value, for: account)
        return value
    }

    static func delete(_ account: String) {
        Keychain.delete(account)
        var backup = loadBackup()
        backup[account] = nil
        writeBackup(backup)
    }

    /// Crea la copia de respaldo de contraseñas que solo están en el Llavero (instalaciones previas).
    static func ensureBackup(for accounts: [String]) {
        var backup = loadBackup()
        var changed = false
        for account in accounts where backup[account] == nil {
            if let value = Keychain.get(account), !value.isEmpty {
                backup[account] = value
                changed = true
            }
        }
        if changed { writeBackup(backup) }
    }

    private static func loadBackup() -> [String: String] {
        guard let data = try? Data(contentsOf: fileURL),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return dict
    }

    private static func writeBackup(_ dict: [String: String]) {
        guard let data = try? JSONEncoder().encode(dict) else { return }
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var url = fileURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
