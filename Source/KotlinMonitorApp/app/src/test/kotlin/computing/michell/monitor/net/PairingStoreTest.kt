package computing.michell.monitor.net

/* Endpoint pairing records. The Android file is encrypted; this map is the
   same key layout without a keystore. (c) 2026 Michell Computing. */

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class PairingStoreTest {
  @Test
  fun editsSurviveRestartWithoutMovingTokensOrDuplicatingEndpoints() {
    val map = MemoryPairingMap()
    val store = PairingStore(map)
    val original = EndpointPairing("linux", 1, "pin", "client", "secret")
    store.save(original)
    store.save(original.copy(address = "windows", token = "other"))
    val linux = store.settings().first { it.address == "linux" }
    store.saveSettings(linux.copy(name = "Laptop"))
    assertEquals("Laptop", PairingStore(map).settings().first { it.id == linux.id }.caption)
    val unfinished = linux.copy(address = "office", port = "", pin = "abc", name = "")
    store.saveSettings(unfinished)
    assertEquals(unfinished, PairingStore(map).settings().first { it.id == linux.id })
    assertEquals("office", unfinished.caption)
    val edited = unfinished.copy(port = "1234")
    store.saveSettings(edited, select = true)
    val reopened = PairingStore(map)
    assertEquals(linux.id, reopened.selectedProfile())
    assertEquals(2, reopened.settings().size)
    assertEquals(original, reopened.lookup("linux", 1))
    assertEquals("", reopened.lookup("office", 1234).token)
    assertEquals("other", reopened.lookup("windows", 1).token)
  }

  @Test
  fun namesSurviveCredentialRefreshAndCanBeClearedWithoutChangingSelection() {
    val map = MemoryPairingMap()
    val store = PairingStore(map)
    val laptop = EndpointPairing("linux", 1, "pin", "client", "secret")
    val other = laptop.copy(port = 2)
    store.save(laptop)
    store.setName("linux", 1, " Laptop ")
    store.save(laptop.copy(token = "renewed"))
    store.save(other)
    assertEquals(listOf("Laptop", ""), PairingStore(map).connections().map { it.name })
    store.setName("linux", 1, "Work")
    assertEquals("Work", store.nameFor("linux", 1))
    store.setName("linux", 1, "  ")
    assertEquals("", store.nameFor("linux", 1))
    assertEquals(other, store.selected())
    assertEquals("renewed", store.lookup("linux", 1).token)
    store.setName("linux", 1, "Work")
    store.forget("linux", 1)
    assertEquals("", store.nameFor("linux", 1))
  }

  @Test
  fun selectingAnExistingEndpointPreservesBothPairingsAcrossRestart() {
    val map = MemoryPairingMap()
    val store = PairingStore(map)
    val laptop = EndpointPairing("linux", 56122, "pin1", "phone", "token1")
    val desktop = EndpointPairing("windows", 56122, "pin2", "phone", "token2")
    store.save(laptop)
    store.save(desktop)
    store.save(laptop.copy(port = 56123, token = ""))
    store.save(EndpointPairing("unfinished"))
    assertEquals(listOf("linux:56122", "linux:56123", "windows:56122"), store.connections().map { it.label })
    assertEquals("pin1", store.select(store.connections().first()))
    assertEquals(laptop, PairingStore(map).selected())
    assertEquals(desktop, store.lookup(desktop.address, desktop.port))
    store.forget("linux", 56123)
    assertEquals(2, store.connections().size)
  }

  @Test
  fun anUnknownEndpointHasNoToken() {
    val store = PairingStore(MemoryPairingMap())
    val missing = store.lookup("10.1.1.1", 56122)
    assertEquals("", missing.token)
    assertEquals("", missing.pin)
    assertFalse(missing.paired)
    assertEquals("", store.pinFor("10.1.1.1", 56122))
  }
}
