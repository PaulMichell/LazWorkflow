package computing.michell.monitor.net

/* Pulse text applied before Room (c) 2026 Michell Computing. */

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveTailTest {
  @Test
  fun aSuffixAppendsAndAGapDoesNotStitch() {
    val tail = LiveTail()
    val first = tail.apply(itemPulse("hello", bytes = 5, start = 0, gap = false))
    assertEquals("hello", first.blocks.single().body)
    assertTrue(first.matchesRunning)
    assertFalse(first.gapOpen)
    val longer = tail.apply(itemPulse(" world", bytes = 11, start = 5, gap = false))
    assertEquals("hello world", longer.blocks.single().body)
    assertTrue(longer.matchesRunning)
    val mismatched = tail.apply(itemPulse("tail", bytes = 20, start = 99, gap = false))
    assertEquals("hello world", mismatched.blocks.single().body)
    assertFalse(mismatched.matchesRunning)
    val waiting = tail.apply(itemPulse("", bytes = 40, start = 0, gap = true))
    assertEquals("hello world", waiting.blocks.single().body)
    assertTrue(waiting.blocks.single().gap)
    assertTrue(tail.noteFetch("think", open = true).gapOpen)
    val replaced = tail.apply(itemPulse("replaced", bytes = 8, start = 0, gap = true))
    assertEquals("replaced", replaced.blocks.single().body)
    assertTrue(replaced.matchesRunning)
    assertFalse(replaced.gapOpen)
  }

  @Test
  fun aClosedTurnKeepsTheTailAndANewEpochDoesNotAppend() {
    val tail = LiveTail()
    tail.apply("""{"epoch":"e1","live":{"turn_id":"t","turn_index":1,"item":{"id":"think"},"items":[{"id":"think","kind":"thinking","state":"running","bytes":5,"start":0,"text":"hello","gap":false}]}}""")
    val frozen = tail.apply("""{"epoch":"e1","closed_turn":"t","live":null}""")
    assertTrue(frozen.frozen)
    assertEquals("hello", frozen.closedBlocks.single().body)
    val restarted = tail.apply("""{"epoch":"e2","live":{"turn_id":"t2","turn_index":1,"item":{"id":"think"},"items":[{"id":"think","kind":"thinking","state":"running","bytes":11,"start":5,"text":" world","gap":false}]}}""")
    assertEquals("", restarted.blocks.single().body)
    assertTrue(restarted.gapOpen)
    assertEquals("", restarted.closedTurnId)
  }

  @Test
  fun anOutlineKeepsTheHeldBody() {
    val tail = LiveTail()
    tail.apply(itemPulse("held", bytes = 4, start = 0, gap = false))
    val outline = tail.apply(
      """{"live":{"turn_id":"t","turn_index":1,"item":{"id":"think"},"items":[{"id":"think","kind":"thinking","state":"running","bytes":4}]}}"""
    )
    assertEquals("held", outline.blocks.single().body)
    assertTrue(outline.matchesRunning)
  }

  @Test
  fun aFetchFillsAGapAndTheCursorClaimsThoseBytes() {
    val tail = LiveTail()
    tail.apply(itemPulse("", bytes = 11, start = 0, gap = true))
    assertTrue(tail.noteFetch("think", open = true).gapOpen)
    assertEquals(0, tail.heldCursor().bytes)
    val filled = tail.acceptFetch("think", "hello world", 2, 11)
    assertEquals("hello world", filled.blocks.single().body)
    assertFalse(filled.gapOpen)
    assertEquals("think", tail.heldCursor().id)
    assertEquals(11, tail.heldCursor().bytes)
  }

  /** A gap is Catching up only while a fetch for it is queued or running. */
  @Test
  fun aGapWithNoFetchOpenDoesNotHoldCatchingUp() {
    val tail = LiveTail()
    val published = ArrayList<LiveTailSnapshot>()
    val waiting = tail.apply(itemPulse("", bytes = 11, start = 0, gap = true))
    assertTrue(waiting.blocks.single().gap)
    assertFalse("no fetch is open", waiting.gapOpen)
    assertTrue(tail.noteFetch("think", open = true) { published += it }.gapOpen)
    assertEquals(1, published.size)
    tail.noteFetch("think", open = true) { published += it }
    assertEquals("an unchanged fetch set published again", 1, published.size)
    val ended = tail.noteFetch("think", open = false) { published += it }
    assertTrue("the block is still short", ended.blocks.single().gap)
    assertFalse("an ended fetch kept Catching up", ended.gapOpen)
    assertEquals(2, published.size)
    tail.noteFetch("think", open = true)
    val nextTurn = tail.apply(
      """{"live":{"turn_id":"t2","turn_index":2,"item":{"id":"think"},"items":[{"id":"think","kind":"thinking","state":"running","bytes":11,"start":0,"text":"","gap":true}]}}"""
    )
    assertFalse("a fetch from the last turn counted", nextTurn.gapOpen)
  }
}

private fun itemPulse(text: String, bytes: Int, start: Int, gap: Boolean): String {
  return """{"live":{"turn_id":"t","turn_index":1,"item":{"id":"think","kind":"thinking","state":"running","bytes":$bytes},"items":[{"id":"think","kind":"thinking","state":"running","title":"Thinking","bytes":$bytes,"start":$start,"text":"$text","gap":$gap,"more":false}]}}"""
}
