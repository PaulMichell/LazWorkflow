package computing.michell.monitor.net

/* Wi-Fi association identity. Signal ticks are not roams. (c) 2026 Michell Computing. */

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WifiRouteTest {
  @Test
  fun aSignalTickDoesNotChangeTheAssociation() {
    val current = RouteIdentity(7, "80:72:15:e3:15:5d", 5180, "192.168.0.5")
    assertFalse(routeIdentityChanged(current, current.copy()))
  }

  @Test
  fun aBssidChangeIsARoam() {
    val current = RouteIdentity(7, "80:72:15:e3:15:5d", 5180, "192.168.0.5")
    val other = current.copy(bssid = "80:72:15:e3:15:5a", frequencyMhz = 2462)
    assertTrue(routeIdentityChanged(current, other))
  }

  @Test
  fun aRedactedBssidUsesFrequencyWhenBothBandsAreKnown() {
    val current = RouteIdentity(7, "", 5180, "192.168.0.5")
    assertFalse(routeIdentityChanged(current, current.copy()))
    assertTrue(routeIdentityChanged(current, current.copy(frequencyMhz = 2462)))
  }

  @Test
  fun anUnknownFrequencyDoesNotLookLikeARoam() {
    val current = RouteIdentity(7, "", 0, "192.168.0.5")
    assertFalse(routeIdentityChanged(current, current.copy(frequencyMhz = 5180)))
    assertFalse(routeIdentityChanged(current.copy(frequencyMhz = 5180), current))
  }

  @Test
  fun anAddressChangeIsARouteChange() {
    val current = RouteIdentity(7, "80:72:15:e3:15:5d", 5180, "192.168.0.5")
    assertTrue(routeIdentityChanged(current, current.copy(addresses = "192.168.0.9")))
    assertFalse(routeIdentityChanged(current, current.copy(addresses = "")))
  }

  @Test
  fun aDifferentNetworkHandleIsARouteChange() {
    val current = RouteIdentity(7, "", 0, "")
    assertTrue(routeIdentityChanged(current, current.copy(handle = 8)))
  }

  @Test
  fun aRedactedBssidIsNotAnIdentity() {
    assertEquals("", usableBssid("02:00:00:00:00:00"))
    assertEquals("", usableBssid("00:00:00:00:00:00"))
    assertEquals("", usableBssid(null))
    assertEquals("", usableBssid("  "))
    assertEquals("80:72:15:e3:15:5d", usableBssid("80:72:15:E3:15:5D"))
  }

  @Test
  fun aLinkPropertyTickDoesNotCancelUnlessTheAddressChanges() {
    val current = RouteIdentity(7, "80:72:15:e3:15:5d", 5180, "192.168.0.5")
    val first = linkPropertyUpdate(null, 7, "192.168.0.5")
    assertFalse(first.second)
    val same = linkPropertyUpdate(current, 7, "192.168.0.5")
    assertFalse(same.second)
    assertEquals(current.bssid, same.first.bssid)
    val moved = linkPropertyUpdate(current, 7, "192.168.0.9")
    assertTrue(moved.second)
    assertEquals(current.bssid, moved.first.bssid)
  }
}
