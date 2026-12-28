package computing.michell.monitor.data

/* Room rows for the pulse-and-fetch cache (c) 2026 Michell Computing.

   The assistant key is the endpoint. A conversation is stored under that
   endpoint, so a later assistant can keep the same conversation id. Replacing
   the configured endpoint leaves the previous rows in place. Turns record the
   same key so retention and sync stay on that assistant. The token itself
   stays in encrypted preferences. updatedAt and modifiedAt are the retention
   clocks. A conversation's updatedAt is its creation time once the host has
   listed it, which gives the order of the desktop History list. Its etag is
   written only by a turns page, and vouches for the stored turns. Catalogue 3
   tables are not recreated. */

import androidx.room3.ColumnInfo
import androidx.room3.Entity
import androidx.room3.ForeignKey
import androidx.room3.Index
import androidx.room3.PrimaryKey

@Entity(tableName = "host")
data class HostRow(
  @PrimaryKey val endpoint: String,
  val pin: String,
  val tokenRef: String,
  val lastEpoch: String,
  val lastRev: Long,
  // The plan the desktop last had open. Empty means it had none. Null means it has not said.
  val planPath: String? = null
)

@Entity(
  tableName = "conversation",
  primaryKeys = ["host", "id"],
  foreignKeys = [
    ForeignKey(
      entity = HostRow::class,
      parentColumns = ["endpoint"],
      childColumns = ["host"],
      onDelete = ForeignKey.CASCADE
    )
  ],
  indices = [Index("host"), Index("updatedAt")]
)
data class ConversationRow(
  val id: String,
  val host: String,
  val title: String,
  val etag: String,
  val turnCount: Int,
  val current: Boolean,
  val updatedAt: Long
)

@Entity(
  tableName = "turn",
  foreignKeys = [
    ForeignKey(
      entity = ConversationRow::class,
      parentColumns = ["host", "id"],
      childColumns = ["host", "conversationId"],
      onDelete = ForeignKey.CASCADE
    )
  ],
  indices = [Index("host", "conversationId"), Index("conversationId"), Index("conversationId", "turnIndex")]
)
data class TurnRow(
  @PrimaryKey val id: String,
  val conversationId: String,
  @ColumnInfo(name = "turnIndex") val index: Int,
  val etag: String,
  val prompt: String,
  val mode: String,
  val createdAt: Long,
  val outcome: String,
  val duration: Int,
  val errorText: String,
  val clientCommandId: String,
  val host: String
)

@Entity(
  tableName = "item",
  foreignKeys = [
    ForeignKey(
      entity = TurnRow::class,
      parentColumns = ["id"],
      childColumns = ["turnId"],
      onDelete = ForeignKey.CASCADE
    )
  ],
  indices = [Index("turnId"), Index("turnId", "ordinal")]
)
data class ItemRow(
  @PrimaryKey val id: String,
  val turnId: String,
  val ordinal: Int,
  val kind: String,
  val state: String,
  val title: String,
  val toolName: String,
  val body: String,
  val revision: Long,
  val epoch: String, // Host epoch of the downloaded body.
  val byteLength: Long,
  val durationMs: Int = 0,
  // Null means the cached body has no verified revision, including rows migrated from version 3.
  val bodyRevision: Long? = null
)

@Entity(
  tableName = "image",
  foreignKeys = [
    ForeignKey(
      entity = TurnRow::class,
      parentColumns = ["id"],
      childColumns = ["turnId"],
      onDelete = ForeignKey.CASCADE
    )
  ],
  indices = [Index("turnId"), Index("itemId"), Index("modifiedAt")]
)
data class ImageRow(
  @PrimaryKey val id: String,
  val turnId: String,
  val itemId: String,
  val name: String,
  val size: Long,
  val localPath: String,
  val modifiedAt: Long
)

@Entity(
  tableName = "plan",
  primaryKeys = ["host", "path"],
  foreignKeys = [
    ForeignKey(
      entity = HostRow::class,
      parentColumns = ["endpoint"],
      childColumns = ["host"],
      onDelete = ForeignKey.CASCADE
    )
  ],
  indices = [Index("host")]
)
data class PlanCacheRow(
  val host: String,
  val path: String,
  val title: String,
  val etag: String,
  val rowsJson: String,
  val documentText: String
)

const val OutboxPending = "pending"
const val OutboxSending = "sending"
const val OutboxSent = "sent"
const val OutboxFailed = "failed"

@Entity(
  tableName = "outbox",
  foreignKeys = [
    ForeignKey(
      entity = HostRow::class,
      parentColumns = ["endpoint"],
      childColumns = ["host"],
      onDelete = ForeignKey.CASCADE
    )
  ],
  indices = [Index("host"), Index("createdAt")]
)
data class OutboxRow(
  @PrimaryKey val commandId: String,
  val host: String,
  val type: String,
  val argsJson: String,
  val createdAt: Long,
  val state: String,
  val lastError: String
) {
  val unsent: Boolean
    get() = state != OutboxSent
}
