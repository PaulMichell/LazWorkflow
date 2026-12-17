package computing.michell.monitor.net

/* Endpoint pairing records. The Android file is encrypted; this map is the
   same key layout without a keystore. (c) 2026 Michell Computing. */

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class PairingStoreTest {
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
