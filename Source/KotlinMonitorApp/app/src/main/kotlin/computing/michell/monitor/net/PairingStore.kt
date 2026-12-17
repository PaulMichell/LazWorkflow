package computing.michell.monitor.net

/* Pairings stored by endpoint. The token lives in encrypted preferences.
   (c) 2026 Michell Computing.

   Catalogue 3 pairings are not read. Address and port select the record.
   Each record keeps its own pin, client id and token. */

import android.content.Context
import android.content.SharedPreferences
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import computing.michell.monitor.ui.model.MonitorLimits
import java.security.KeyStore
import java.util.UUID

data class EndpointPairing(
  val address: String = "",
  val port: Int = MonitorLimits.ListenPort,
  val pin: String = "",
  val clientId: String = "",
  val token: String = ""
) {
  val paired: Boolean
    get() = clientId.isNotEmpty() && token.isNotEmpty()
}

/** The pin for one host, read when a call starts and again at the handshake. */
fun interface PinSource {
  fun pinFor(host: String, port: Int): String
}

data class SavedConnection(val address: String, val port: Int, val name: String = "") {
  val label: String get() = if (':' in address) "[$address]:$port" else "$address:$port"
}

/** Keep incomplete form values separate from the credentials of a verified endpoint. */
data class ConnectionSettings(val id: String, val address: String, val port: String, val name: String, val pin: String) {
  val endpoint get() = monitorEndpoint(address, port.trim().ifEmpty { MonitorLimits.ListenPort.toString() }.toIntOrNull() ?: 0)
  val endpointId get() = endpoint?.let { SavedConnection(it.host, it.port).label }
  val caption get() = name.trim().ifEmpty { address.trim().ifEmpty { "New connection" } }
}

internal interface PairingMap {
  fun applySettings(fields: Map<String, String>) = update(fields)
  fun entries(): Map<String, *>
  fun get(key: String): String?
  fun update(values: Map<String, String>, remove: Set<String> = emptySet())
}

internal class MemoryPairingMap : PairingMap {
  val values = linkedMapOf<String, String>()

  override fun entries() = values.toMap()
  override fun get(key: String): String? = values[key]

  override fun update(values: Map<String, String>, remove: Set<String>) {
    remove.forEach(this.values::remove)
    this.values.putAll(values)
  }
}

class PairingStore internal constructor(private val values: PairingMap) : PinSource {
  constructor(context: Context) : this(EncryptedPairingMap(context.applicationContext))

  @Synchronized
  fun lookup(address: String, port: Int): EndpointPairing {
    val host = address.trim()
    val prefix = prefix(host, port)
    return EndpointPairing(
      host,
      port,
      values.get(prefix + KeyPin).orEmpty(),
      values.get(prefix + KeyClientId).orEmpty(),
      values.get(prefix + KeyToken).orEmpty()
    )
  }

  @Synchronized
  fun selected(): EndpointPairing {
    val address = values.get(KeySelectedAddress).orEmpty()
    val port = values.get(KeySelectedPort)?.toIntOrNull() ?: MonitorLimits.ListenPort
    return lookup(address, port)
  }

  /** Discover existing pairings without a second index or exposing secrets to Compose. */
  @Synchronized
  fun connections(): List<SavedConnection> = values.entries().mapNotNull { (key, value) ->
    if (!key.startsWith("endpoint/") || !key.endsWith("/$KeyClientId") || value !is String || value.isBlank())
      return@mapNotNull null
    val path = key.removePrefix("endpoint/").removeSuffix("/$KeyClientId")
    val port = path.substringBefore('/').toIntOrNull() ?: return@mapNotNull null
    val host = path.substringAfter('/', "")
    if (host.isBlank() || port !in 1..65535) null else SavedConnection(host, port, nameFor(host, port))
  }.sortedWith(compareBy({ it.address }, { it.port }))

  @Synchronized
  fun saveSettings(settings: ConnectionSettings, select: Boolean = false) {
    val fields = mutableMapOf<String, String>()
    fun add(record: ConnectionSettings) {
      val key = "settings/${record.id}/"
      fields[key + "address"] = record.address
      fields[key + "port"] = record.port
      fields[key + KeyName] = record.name
      fields[key + KeyPin] = record.pin
    }
    // Import legacy endpoints once. A later address edit must not resurrect the old pairing as a second row.
    if (values.get(KeyProfiles) == null) {
      settings().forEach(::add)
      fields[KeyProfiles] = "1"
    }
    add(settings)
    if (select) fields[KeyProfile] = settings.id
    values.applySettings(fields)
  }

  @Synchronized
  fun selectedProfile() = values.get(KeyProfile)

  @Synchronized
  fun settings(): List<ConnectionSettings> {
    val entries = values.entries()
    val edits = entries.keys.filter { it.startsWith("settings/") && it.endsWith("/address") }.map { key ->
      val prefix = key.removeSuffix("address")
      fun field(name: String) = (entries[prefix + name] as? String).orEmpty()
      ConnectionSettings(prefix.removePrefix("settings/").dropLast(1), field("address"), field("port"), field(KeyName), field(KeyPin))
    }
    if (entries.containsKey(KeyProfiles)) return edits.sortedBy { it.id }
    return connections().map { ConnectionSettings(it.label, it.address, it.port.toString(), it.name, lookup(it.address, it.port).pin) }
  }

  @Synchronized
  fun nameFor(address: String, port: Int) = values.get(prefix(address, port) + KeyName).orEmpty()

  @Synchronized
  fun setName(address: String, port: Int, name: String) {
    val key = prefix(address, port) + KeyName
    if (name.isBlank()) values.update(emptyMap(), setOf(key))
    else values.update(mapOf(key to name.trim()))
  }

  @Synchronized
  fun select(connection: SavedConnection): String {
    val record = lookup(connection.address, connection.port)
    require(record.clientId.isNotBlank())
    values.update(selection(record))
    return record.pin
  }

  @Synchronized
  fun clientIdentity(existing: String): String {
    values.get(KeyInstallationId)?.takeIf { it.isNotBlank() }?.let { return it }
    val identity = existing.ifBlank { UUID.randomUUID().toString() }
    values.update(mapOf(KeyInstallationId to identity))
    return identity
  }

  @Synchronized
  fun save(pairing: EndpointPairing) {
    val record = pairing.copy(address = pairing.address.trim())
    values.update(fields(record) + selection(record))
  }

  @Synchronized
  fun forget(address: String, port: Int) {
    values.update(emptyMap(), fields(EndpointPairing(address.trim(), port)).keys + (prefix(address.trim(), port) + KeyName))
  }

  override fun pinFor(host: String, port: Int): String = lookup(host, port).pin

  private fun prefix(address: String, port: Int) = "endpoint/$port/$address/"

  private fun selection(record: EndpointPairing) = mapOf(
    KeySelectedAddress to record.address,
    KeySelectedPort to record.port.toString()
  )

  private fun fields(record: EndpointPairing) = mapOf(
    KeyPin to record.pin,
    KeyClientId to record.clientId,
    KeyToken to record.token
  ).mapKeys { prefix(record.address, record.port) + it.key }

  companion object {
    const val PreferenceFile = "computing.michell.monitor.pairings"
    private const val KeyInstallationId = "installation_id"
    private const val KeySelectedAddress = "selected_address"
    private const val KeySelectedPort = "selected_port"
    private const val KeyProfiles = "profiles_imported"
    private const val KeyProfile = "selected_profile"
    private const val KeyName = "name"
    private const val KeyPin = "pin"
    private const val KeyClientId = "client_id"
    private const val KeyToken = "token"
  }
}

/** The token, pin and client id share this file so the token is never plaintext. */
private class EncryptedPairingMap(context: Context) : PairingMap {
  private val appContext = context.applicationContext
  private var preferences: SharedPreferences = encryptedPreferences(appContext)

  override fun entries() = preferences.all

  override fun applySettings(fields: Map<String, String>) {
    val editor = preferences.edit()
    fields.forEach { (key, value) -> editor.putString(key, value) }
    editor.apply()
  }

  override fun get(key: String): String? {
    return try {
      preferences.getString(key, null)
    } catch (error: Exception) {
      preferences = recover(appContext)
      null
    }
  }

  override fun update(values: Map<String, String>, remove: Set<String>) {
    val keys = values.keys + remove
    val previous = keys.associateWith { preferences.getString(it, null) }
    val editor = preferences.edit()
    remove.forEach(editor::remove)
    for ((key, value) in values) editor.putString(key, value)
    if (!editor.commit()) {
      // SharedPreferences updates its in-memory snapshot even when the disk write fails.
      val restore = preferences.edit()
      for ((key, value) in previous) {
        if (value == null) restore.remove(key) else restore.putString(key, value)
      }
      restore.commit()
      throw java.io.IOException("Could not save the pairing.")
    }
  }
}

private fun encryptedPreferences(context: Context): SharedPreferences {
  return try {
    openEncryptedPreferences(context)
  } catch (error: Exception) {
    recover(context)
  }
}

private fun recover(context: Context): SharedPreferences {
  forgetEncryptedPairings(context)
  return openEncryptedPreferences(context)
}

private const val PairingKeyAlias = "computing.michell.monitor.pairings.key"

private fun openEncryptedPreferences(context: Context): SharedPreferences {
  val masterKey = MasterKey.Builder(context, PairingKeyAlias)
    .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
    .build()
  return EncryptedSharedPreferences.create(
    context,
    PairingStore.PreferenceFile,
    masterKey,
    EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
    EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM
  )
}

private fun forgetEncryptedPairings(context: Context) {
  try {
    context.deleteSharedPreferences(PairingStore.PreferenceFile)
  } catch (error: Exception) {
    context.getSharedPreferences(PairingStore.PreferenceFile, Context.MODE_PRIVATE).edit().clear().commit()
  }
  try {
    val store = KeyStore.getInstance("AndroidKeyStore")
    store.load(null)
    store.deleteEntry(PairingKeyAlias)
  } catch (error: Exception) {
    // The alias may already be gone. Opening must still continue.
  }
}