package computing.michell.monitor.data

/* Cache queries. Replace is by primary key. Conversations come back newest first.
   The configured-assistant queries return one endpoint. Retention runs in one
   transaction for that endpoint only, so a dropped conversation's images are
   gone before the byte budget is applied. (c) 2026 Michell Computing.

   Sync updates an existing host or conversation with UPDATE. INSERT OR REPLACE
   would delete the row first and cascade away its turns. */

import androidx.room3.Dao
import androidx.room3.Insert
import androidx.room3.OnConflictStrategy
import androidx.room3.Query
import androidx.room3.Transaction
import kotlinx.coroutines.flow.Flow

data class PlanChoiceRow(val path: String, val title: String)

@Dao
abstract class MonitorDao {
  @Insert(onConflict = OnConflictStrategy.REPLACE)
  abstract fun replaceHost(row: HostRow)

  @Query("SELECT * FROM host ORDER BY endpoint")
  abstract fun hosts(): List<HostRow>

  @Query("SELECT * FROM host WHERE endpoint = :endpoint")
  abstract fun host(endpoint: String): HostRow?

  @Query("UPDATE host SET lastEpoch = :epoch, lastRev = :rev WHERE endpoint = :endpoint")
  abstract fun updateHostCursor(endpoint: String, epoch: String, rev: Long)

  @Insert(onConflict = OnConflictStrategy.REPLACE)
  abstract fun replaceConversation(row: ConversationRow)

  @Query("SELECT * FROM conversation ORDER BY updatedAt DESC, id DESC")
  abstract fun conversations(): List<ConversationRow>

  @Query("SELECT * FROM conversation WHERE host = :endpoint ORDER BY updatedAt DESC, id DESC")
  abstract fun conversationsForAssistant(endpoint: String): List<ConversationRow>

  @Query("SELECT * FROM conversation ORDER BY updatedAt DESC, id DESC")
  abstract fun observeConversations(): Flow<List<ConversationRow>>

  @Query("SELECT * FROM conversation WHERE host = :endpoint AND id = :id")
  abstract fun conversation(endpoint: String, id: String): ConversationRow?

  @Query("UPDATE conversation SET title = :title, etag = :etag, turnCount = :turnCount WHERE host = :endpoint AND id = :id")
  abstract fun updateConversation(endpoint: String, id: String, title: String, etag: String, turnCount: Int)

  /** The host's creation time. A chat first stored from a pulse only has the time the phone saw it. */
  @Query("UPDATE conversation SET updatedAt = :createdAt WHERE host = :endpoint AND id = :id AND updatedAt != :createdAt")
  abstract fun dateConversation(endpoint: String, id: String, createdAt: Long)

  /** Changes when a listed chat is added, removed, dated or titled. The titles are whole prompts, so they are not read out. */
  @Query("SELECT COUNT(*) || ':' || COALESCE(SUM(updatedAt), 0) || ':' || COALESCE(SUM(LENGTH(title)), 0) FROM conversation WHERE host = :endpoint")
  abstract fun conversationListKey(endpoint: String): String

  @Query("UPDATE host SET planPath = :path WHERE endpoint = :endpoint")
  abstract fun updateHostPlan(endpoint: String, path: String)

  @Query("UPDATE conversation SET current = (id = :id) WHERE host = :host AND current != (id = :id)")
  abstract fun selectCurrentConversation(host: String, id: String)

  @Insert(onConflict = OnConflictStrategy.REPLACE)
  abstract fun replaceTurn(row: TurnRow)

  @Query("SELECT * FROM turn WHERE conversationId = :conversationId ORDER BY turnIndex, id")
  abstract fun turns(conversationId: String): List<TurnRow>

  @Query("SELECT * FROM turn WHERE host = :endpoint AND conversationId = :conversationId ORDER BY turnIndex, id")
  abstract fun turnsForAssistant(endpoint: String, conversationId: String): List<TurnRow>

  @Query("SELECT * FROM turn WHERE host = :endpoint ORDER BY createdAt, id")
  abstract fun turnsForHost(endpoint: String): List<TurnRow>

  @Query("SELECT * FROM turn ORDER BY turnIndex, id")
  abstract fun observeTurns(): Flow<List<TurnRow>>

  @Query("SELECT COUNT(*) FROM turn WHERE host = :endpoint AND conversationId = :conversationId AND outcome != :excludedOutcome")
  abstract fun countStoredTurns(endpoint: String, conversationId: String, excludedOutcome: String): Int

  /** Stored turns saved with the host's old in-flight marker. A page read from 0 gives them their place. */
  @Query("SELECT COUNT(*) FROM turn WHERE host = :endpoint AND conversationId = :conversationId AND turnIndex < 0 AND outcome != :excludedOutcome")
  abstract fun countMisplacedTurns(endpoint: String, conversationId: String, excludedOutcome: String): Int

  @Query("SELECT COUNT(item.id) FROM item INNER JOIN turn ON turn.id = item.turnId WHERE turn.host = :endpoint AND turn.conversationId = :conversationId AND turn.outcome != :excludedOutcome")
  abstract fun countStoredItems(endpoint: String, conversationId: String, excludedOutcome: String): Int

  @Query("SELECT * FROM turn WHERE id = :id")
  abstract fun turn(id: String): TurnRow?

  @Query("UPDATE turn SET conversationId = :conversationId, turnIndex = :index, etag = :etag, prompt = :prompt, mode = :mode, createdAt = :createdAt, outcome = :outcome, duration = :duration, errorText = :errorText, clientCommandId = :clientCommandId WHERE id = :id")
  abstract fun updateTurn(id: String, conversationId: String, index: Int, etag: String, prompt: String, mode: String, createdAt: Long, outcome: String, duration: Int, errorText: String, clientCommandId: String)

  @Query("DELETE FROM turn WHERE id = :id")
  abstract fun deleteTurn(id: String)

  @Insert(onConflict = OnConflictStrategy.REPLACE)
  abstract fun replaceItem(row: ItemRow)

  @Query("SELECT * FROM item WHERE turnId = :turnId ORDER BY ordinal, id")
  abstract fun items(turnId: String): List<ItemRow>

  /** Same rows without the body. A body over the Android cursor window makes [items] throw. */
  @Query("SELECT id, turnId, ordinal, kind, state, title, toolName, '' AS body, revision, epoch, byteLength, durationMs, bodyRevision FROM item WHERE turnId = :turnId ORDER BY ordinal, id")
  abstract fun itemOutlines(turnId: String): List<ItemRow>

  @Query("SELECT * FROM item ORDER BY ordinal, id")
  abstract fun observeItems(): Flow<List<ItemRow>>

  @Query("SELECT * FROM item WHERE id = :id")
  abstract fun item(id: String): ItemRow?

  @Query("SELECT substr(body, 1, :limit) FROM item WHERE id = :id")
  abstract fun itemBodyPrefix(id: String, limit: Int): String?

  @Query("DELETE FROM item WHERE turnId = :turnId")
  abstract fun deleteItemsForTurn(turnId: String)

  @Query("DELETE FROM item WHERE id = :id")
  abstract fun deleteItem(id: String)

  @Insert(onConflict = OnConflictStrategy.REPLACE)
  abstract fun replaceImage(row: ImageRow)

  @Query("SELECT * FROM image WHERE id = :id")
  abstract fun image(id: String): ImageRow?

  @Query("SELECT * FROM image WHERE id IN (:ids)")
  abstract fun imagesById(ids: List<String>): List<ImageRow>

  @Query("SELECT * FROM image WHERE itemId = :itemId")
  abstract fun imagesForItem(itemId: String): List<ImageRow>

  @Query("SELECT image.* FROM image INNER JOIN turn ON turn.id = image.turnId WHERE turn.host = :endpoint AND turn.conversationId = :conversationId")
  abstract fun imagesForConversation(endpoint: String, conversationId: String): List<ImageRow>

  @Query("SELECT * FROM image ORDER BY name, id")
  abstract fun imagesByName(): List<ImageRow>

  @Query("SELECT * FROM image ORDER BY name, id")
  abstract fun observeImages(): Flow<List<ImageRow>>

  @Query("SELECT * FROM image ORDER BY modifiedAt, id")
  abstract fun images(): List<ImageRow>

  @Query("SELECT image.id AS id, image.turnId AS turnId, image.itemId AS itemId, image.name AS name, image.size AS size, image.localPath AS localPath, image.modifiedAt AS modifiedAt FROM image INNER JOIN turn ON turn.id = image.turnId WHERE turn.host = :endpoint ORDER BY image.modifiedAt, image.id")
  abstract fun imagesForAssistant(endpoint: String): List<ImageRow>

  @Insert(onConflict = OnConflictStrategy.REPLACE)
  abstract fun replacePlan(row: PlanCacheRow)

  @Query("SELECT * FROM plan ORDER BY path, host")
  abstract fun plans(): List<PlanCacheRow>

  @Query("SELECT * FROM plan WHERE host = :endpoint ORDER BY path")
  abstract fun plansForAssistant(endpoint: String): List<PlanCacheRow>

  @Query("SELECT path, title FROM plan WHERE host = :endpoint AND path != :excludedPath ORDER BY path")
  abstract fun planChoicesForAssistant(endpoint: String, excludedPath: String): List<PlanChoiceRow>

  @Query("SELECT * FROM plan ORDER BY path, host")
  abstract fun observePlans(): Flow<List<PlanCacheRow>>

  @Query("SELECT * FROM plan WHERE host = :host AND path = :path")
  abstract fun plan(host: String, path: String): PlanCacheRow?

  /** 1 when the stored document is not [shown], otherwise 0. The text itself is not read out. */
  @Query("SELECT COUNT(*) FROM plan WHERE host = :host AND path = :path AND documentText != :shown")
  abstract fun countChangedPlanText(host: String, path: String, shown: String): Int

  @Insert(onConflict = OnConflictStrategy.REPLACE)
  abstract fun replaceOutbox(row: OutboxRow)

  @Query("SELECT * FROM outbox ORDER BY createdAt, commandId")
  abstract fun outbox(): List<OutboxRow>

  @Query("SELECT * FROM outbox WHERE host = :endpoint ORDER BY createdAt, commandId")
  abstract fun outboxForAssistant(endpoint: String): List<OutboxRow>

  @Query("SELECT * FROM outbox ORDER BY createdAt, commandId")
  abstract fun observeOutbox(): Flow<List<OutboxRow>>

  @Query("SELECT * FROM outbox WHERE commandId = :id")
  abstract fun outboxItem(id: String): OutboxRow?

  @Query("DELETE FROM outbox WHERE commandId = :id")
  abstract fun deleteOutbox(id: String)

  @Query("DELETE FROM conversation WHERE host = :endpoint AND id IN (:ids)")
  abstract fun deleteConversations(endpoint: String, ids: List<String>)

  @Query("DELETE FROM image WHERE id IN (:ids)")
  abstract fun deleteImages(ids: List<String>)

  @Transaction
  open fun retain(endpoint: String, limits: RetentionLimits): RetentionRemoval {
    val droppedConversations = conversationsToDrop(conversationsForAssistant(endpoint), limits.conversationCap, endpoint)
    val conversationIds = droppedConversations.map { it.id }.toSet()
    val conversationImages = if (conversationIds.isEmpty()) emptyList() else images().filter { image ->
      val owner = turn(image.turnId)
      owner != null && owner.host == endpoint && owner.conversationId in conversationIds
    }
    if (conversationIds.isNotEmpty()) deleteConversations(endpoint, conversationIds.toList())
    val droppedImages = imagesToDrop(imagesForAssistant(endpoint), limits.imageBudgetBytes)
    val imageIds = droppedImages.map { it.id }
    if (imageIds.isNotEmpty()) deleteImages(imageIds)
    return RetentionRemoval(droppedConversations, conversationImages + droppedImages)
  }

  @Transaction
  open fun write(block: () -> Unit) {
    block()
  }
}
