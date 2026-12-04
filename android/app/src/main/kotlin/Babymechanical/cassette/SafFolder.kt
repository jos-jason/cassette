package Babymechanical.cassette

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import java.io.FileInputStream
import java.io.IOException

/// The sync folder as the system's folder picker (the Storage Access
/// Framework) gives it: a tree of documents with no path. Paths here are
/// relative to the picked folder, with "/" (`devices/<id>.jsonl`), as in
/// lib/sync/engine/folder_store.dart. Calls block: run them off the main thread.
class SafFolder(private val context: Context) {
    data class Child(val id: String, val name: String, val isDir: Boolean, val size: Long, val modified: Long)

    private val resolver get() = context.contentResolver

    private fun treeOf(uri: String): Uri = Uri.parse(uri)

    private fun docUri(tree: Uri, id: String): Uri = DocumentsContract.buildDocumentUriUsingTree(tree, id)

    private fun children(tree: Uri, id: String): List<Child> {
        val uri = DocumentsContract.buildChildDocumentsUriUsingTree(tree, id)
        val columns = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
        )
        val out = ArrayList<Child>()
        resolver.query(uri, columns, null, null, null)?.use { c ->
            while (c.moveToNext()) {
                out.add(
                    Child(
                        c.getString(0), c.getString(1) ?: "",
                        c.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR,
                        if (c.isNull(3)) 0 else c.getLong(3),
                        if (c.isNull(4)) 0 else c.getLong(4),
                    )
                )
            }
        }
        return out
    }

    /// The document ID of the folder at [path] ("" is the picked folder), or null.
    private fun dirId(tree: Uri, path: String): String? {
        var id = DocumentsContract.getTreeDocumentId(tree)
        for (part in path.split('/').filter { it.isNotEmpty() }) {
            val next = children(tree, id).firstOrNull { it.isDir && it.name == part } ?: return null
            id = next.id
        }
        return id
    }

    private fun parentAndName(path: String): Pair<String, String> {
        val i = path.lastIndexOf('/')
        return if (i < 0) Pair("", path) else Pair(path.substring(0, i), path.substring(i + 1))
    }

    private fun find(tree: Uri, path: String): Child? {
        val (dir, name) = parentAndName(path)
        val id = dirId(tree, dir) ?: return null
        return children(tree, id).firstOrNull { !it.isDir && it.name == name }
    }

    /// The folder is still reachable and the app still has write permission to it.
    fun rootExists(uri: String): Boolean {
        val tree = treeOf(uri)
        val permitted = resolver.persistedUriPermissions.any { it.uri == tree && it.isReadPermission && it.isWritePermission }
        if (!permitted) return false
        return try {
            val root = docUri(tree, DocumentsContract.getTreeDocumentId(tree))
            resolver.query(root, arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID), null, null, null)?.use { it.moveToFirst() } ?: false
        } catch (e: Exception) {
            false
        }
    }

    fun displayName(uri: String): String? {
        val tree = treeOf(uri)
        val root = docUri(tree, DocumentsContract.getTreeDocumentId(tree))
        return resolver.query(root, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
    }

    fun list(uri: String, dir: String): List<Map<String, Any>> {
        val tree = treeOf(uri)
        val id = dirId(tree, dir) ?: return emptyList()
        return children(tree, id).filter { !it.isDir }.map { mapOf("name" to it.name, "size" to it.size, "modified" to it.modified) }
    }

    fun exists(uri: String, path: String): Boolean = find(treeOf(uri), path) != null

    fun size(uri: String, path: String): Long? = find(treeOf(uri), path)?.size

    fun read(uri: String, path: String, from: Long, to: Long): ByteArray {
        val tree = treeOf(uri)
        val file = find(tree, path) ?: throw IOException("No file at $path")
        val length = (to - from).toInt()
        val buffer = ByteArray(length)
        var got = 0
        val doc = docUri(tree, file.id)
        // A seek is cheap on files and costs a read-through on streams, so
        // try it first.
        val fd = try { resolver.openFileDescriptor(doc, "r") } catch (e: Exception) { null }
        if (fd != null) {
            fd.use {
                val channel = FileInputStream(it.fileDescriptor).channel
                try {
                    channel.position(from)
                    val bb = java.nio.ByteBuffer.wrap(buffer)
                    while (got < length) {
                        val n = channel.read(bb)
                        if (n < 0) break
                        got += n
                    }
                    return if (got == length) buffer else buffer.copyOf(got)
                } catch (e: IOException) {
                    got = 0
                }
            }
        }
        resolver.openInputStream(doc)?.use { input ->
            var skipped = 0L
            while (skipped < from) {
                val n = input.skip(from - skipped)
                if (n <= 0) break
                skipped += n
            }
            while (got < length) {
                val n = input.read(buffer, got, length - got)
                if (n < 0) break
                got += n
            }
        } ?: throw IOException("Can't open $path")
        return if (got == length) buffer else buffer.copyOf(got)
    }

    private fun makeDirs(tree: Uri, dir: String): String {
        var id = DocumentsContract.getTreeDocumentId(tree)
        for (part in dir.split('/').filter { it.isNotEmpty() }) {
            val existing = children(tree, id).firstOrNull { it.isDir && it.name == part }
            id = if (existing != null) existing.id else {
                val made = DocumentsContract.createDocument(resolver, docUri(tree, id), DocumentsContract.Document.MIME_TYPE_DIR, part)
                    ?: throw IOException("Can't make the folder $part")
                DocumentsContract.getDocumentId(made)
            }
        }
        return id
    }

    private fun create(tree: Uri, parentId: String, name: String): Uri {
        var made = DocumentsContract.createDocument(resolver, docUri(tree, parentId), "application/octet-stream", name)
            ?: throw IOException("Can't make the file $name")
        // Some providers add an extension for the type; the name matters here.
        val got = resolver.query(made, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
        if (got != null && got != name) {
            made = DocumentsContract.renameDocument(resolver, made, name) ?: made
        }
        return made
    }

    fun append(uri: String, path: String, bytes: ByteArray) {
        val tree = treeOf(uri)
        val (dir, name) = parentAndName(path)
        val parentId = makeDirs(tree, dir)
        val existing = children(tree, parentId).firstOrNull { !it.isDir && it.name == name }
        val doc = if (existing != null) docUri(tree, existing.id) else create(tree, parentId, name)
        val out = resolver.openOutputStream(doc, "wa") ?: throw IOException("Can't write $path")
        out.use { it.write(bytes) }
    }

    fun rename(uri: String, from: String, to: String) {
        val tree = treeOf(uri)
        val file = find(tree, from) ?: throw IOException("No file at $from")
        val target = find(tree, to)
        if (target != null) DocumentsContract.deleteDocument(resolver, docUri(tree, target.id))
        val (_, newName) = parentAndName(to)
        DocumentsContract.renameDocument(resolver, docUri(tree, file.id), newName) ?: throw IOException("Can't rename $from")
    }

    fun delete(uri: String, path: String) {
        val tree = treeOf(uri)
        val file = find(tree, path) ?: return
        DocumentsContract.deleteDocument(resolver, docUri(tree, file.id))
    }

    /// Gives up the permission the picker gave (the folder is no longer used).
    fun release(uri: String) {
        try {
            resolver.releasePersistableUriPermission(treeOf(uri), android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION or android.content.Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        } catch (e: Exception) {
        }
    }
}
