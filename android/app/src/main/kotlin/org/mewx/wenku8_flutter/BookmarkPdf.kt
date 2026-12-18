package org.mewx.wenku8_flutter

import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.pdf.PdfDocument
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream

/**
 * 档案风「读书笔记」PDF：封面 + 按章节分组 + 摘录/批注，A4 矢量文字。
 * 使用系统字体回退，不依赖打包字体资源，因此对 APK 体积零成本。
 * 输入 JSON 由 Dart 侧组织：
 * {title, author, code, generatedAt, total, chapters:[{title, marks:[{quote, note, kind, at}]}]}
 */
object BookmarkPdf {
    private const val PAGE_W = 595
    private const val PAGE_H = 842
    private const val MARGIN_X = 58f
    private const val CONTENT_TOP = 98f
    private const val CONTENT_BOTTOM = PAGE_H - 76f
    private const val CONTENT_W = PAGE_W - MARGIN_X * 2
    private const val BODY_INDENT = 18f

    private const val INK = 0xFF1B1B1B.toInt()
    private const val MUTED = 0xFF77726A.toInt()
    private const val RULE = 0xFFD8D2C4.toInt()
    private const val ACCENT = 0xFF9A7B4F.toInt()

    private fun paint(size: Float, color: Int, serif: Boolean = false, bold: Boolean = false, tracking: Float = 0f): TextPaint =
        TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            textSize = size
            this.color = color
            typeface = Typeface.create(
                if (serif) "serif" else "sans-serif",
                if (bold) Typeface.BOLD else Typeface.NORMAL,
            )
            if (tracking != 0f) letterSpacing = tracking / size
            isSubpixelText = true
        }

    private fun layout(
        text: String,
        paint: TextPaint,
        width: Float,
        spacing: Float = 1.45f,
        align: Layout.Alignment = Layout.Alignment.ALIGN_NORMAL,
        maxLines: Int = Int.MAX_VALUE,
    ): StaticLayout = StaticLayout.Builder.obtain(text, 0, text.length, paint, width.toInt().coerceAtLeast(1))
        .setAlignment(align)
        .setLineSpacing(0f, spacing)
        .setIncludePad(false)
        .setMaxLines(maxLines)
        .setEllipsize(if (maxLines == Int.MAX_VALUE) null else TextUtils.TruncateAt.END)
        .build()

    private class Block(
        val layout: StaticLayout,
        val gapBefore: Float,
        val gapAfter: Float,
        val indent: Float = 0f,
        val rule: Boolean = false,
        val dividerAfter: Boolean = false,
        val keepWithNext: Boolean = false,
    )

    fun render(json: String): ByteArray {
        val data = JSONObject(json)
        val title = data.optString("title").ifBlank { "未命名" }
        val author = data.optString("author").trim()
        val code = data.optString("code").trim()
        val generatedAt = data.optString("generatedAt").trim()
        val total = data.optInt("total", 0)

        val doc = PdfDocument()
        val pager = Pager(doc, title, code)
        pager.begin()
        pager.cover(title, author, code, generatedAt, total)

        val blocks = mutableListOf<Block>()
        val chapters = data.optJSONArray("chapters")
        if (chapters != null) buildBlocks(chapters, blocks)
        if (blocks.isNotEmpty()) {
            pager.newPage()
            pager.draw(blocks)
        }
        pager.finish()

        val out = ByteArrayOutputStream()
        doc.writeTo(out)
        doc.close()
        return out.toByteArray()
    }

    private fun buildBlocks(chapters: JSONArray, blocks: MutableList<Block>) {
        val metaPaint = paint(9.6f, MUTED, tracking = .4f)
        val headingPaint = paint(13f, INK, bold = true, tracking = .6f)
        val labelPaint = paint(9.2f, MUTED, bold = true, tracking = 1.2f)
        val quotePaint = paint(11.6f, INK, serif = true)
        val notePaint = paint(10.8f, 0xFF3A3833.toInt(), serif = true)

        for (i in 0 until chapters.length()) {
            val chapter = chapters.optJSONObject(i) ?: continue
            val chapterTitle = chapter.optString("title").ifBlank { "未分章" }.trim()
            val marks = chapter.optJSONArray("marks") ?: continue
            if (marks.length() == 0) continue
            val index = (i + 1).toString().padStart(2, '0')
            blocks.add(
                Block(
                    layout("$index  $chapterTitle", headingPaint, CONTENT_W, spacing = 1.3f),
                    gapBefore = if (blocks.isEmpty()) 6f else 26f,
                    gapAfter = 12f,
                    dividerAfter = true,
                    keepWithNext = true,
                ),
            )
            for (j in 0 until marks.length()) {
                val mark = marks.optJSONObject(j) ?: continue
                val quote = mark.optString("quote").trim()
                val note = mark.optString("note").trim()
                if (quote.isEmpty() && note.isEmpty()) continue
                val kind = mark.optString("kind").ifBlank { "书签" }
                val at = mark.optString("at").trim()
                blocks.add(
                    Block(
                        layout(if (at.isEmpty()) kind else "$kind · $at", metaPaint, CONTENT_W),
                        gapBefore = 14f,
                        gapAfter = 7f,
                    ),
                )
                if (quote.isNotEmpty()) {
                    blocks.add(
                        Block(
                            layout(quote, quotePaint, CONTENT_W - BODY_INDENT, spacing = 1.55f),
                            gapBefore = 0f,
                            gapAfter = if (note.isEmpty()) 2f else 10f,
                            indent = BODY_INDENT,
                            rule = true,
                        ),
                    )
                }
                if (note.isNotEmpty()) {
                    blocks.add(
                        Block(
                            layout("批注", labelPaint, CONTENT_W - BODY_INDENT),
                            gapBefore = 0f,
                            gapAfter = 3f,
                            indent = BODY_INDENT,
                        ),
                    )
                    blocks.add(
                        Block(
                            layout(note, notePaint, CONTENT_W - BODY_INDENT, spacing = 1.5f),
                            gapBefore = 0f,
                            gapAfter = 2f,
                            indent = BODY_INDENT,
                        ),
                    )
                }
            }
        }
    }

    private class Pager(
        private val doc: PdfDocument,
        private val title: String,
        private val code: String,
    ) {
        private var page: PdfDocument.Page? = null
        private var canvas: Canvas? = null
        private var pageNo = 0
        private var y = CONTENT_TOP

        private val rulePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = RULE
            strokeWidth = .7f
        }
        private val accentPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = ACCENT }
        private val coverBrandPaint = paint(9f, ACCENT, bold = true, tracking = 2.2f)
        private val coverTitlePaint = paint(27f, INK, serif = true, bold = true, tracking = .5f)
        private val coverAuthorPaint = paint(12f, 0xFF4A4740.toInt(), serif = true)
        private val coverLabelPaint = paint(8.8f, MUTED, tracking = 1.4f)
        private val coverValuePaint = paint(10.6f, INK)
        private val headerTitlePaint = paint(8.8f, MUTED, tracking = .3f)
        private val headerRightPaint = paint(8.4f, MUTED, tracking = 1.4f).apply {
            textAlign = Paint.Align.RIGHT
        }
        private val footerPaint = paint(8f, MUTED, tracking = 1f)
        private val footerCenterPaint = paint(8.6f, MUTED, tracking = .6f).apply {
            textAlign = Paint.Align.CENTER
        }

        fun begin() {
            pageNo = 0
            newPage()
        }

        fun cover(title: String, author: String, code: String, generatedAt: String, total: Int) {
            val c = canvas ?: return
            var cy = 136f
            c.drawText("DBOOK / READING NOTES", MARGIN_X, cy, coverBrandPaint)
            cy += 12f
            c.drawRect(MARGIN_X, cy, MARGIN_X + 66f, cy + 2f, accentPaint)
            cy += 64f
            val titleLayout = layout(title, coverTitlePaint, CONTENT_W, spacing = 1.28f, maxLines = 3)
            c.save()
            c.translate(MARGIN_X, cy)
            titleLayout.draw(c)
            c.restore()
            cy += titleLayout.height + 20f
            if (author.isNotEmpty()) {
                c.drawText(author, MARGIN_X, cy + 10f, coverAuthorPaint)
                cy += 36f
            }
            c.drawRect(MARGIN_X, cy, PAGE_W - MARGIN_X, cy + .8f, rulePaint)
            cy += 34f
            meta(c, "档案编号", code, cy)
            cy += 25f
            meta(c, "摘录数量", "$total 条", cy)
            cy += 25f
            meta(c, "导出时间", generatedAt, cy)
            c.drawText("由 DBOOK 导出", MARGIN_X, PAGE_H - 92f, footerPaint)
        }

        private fun meta(c: Canvas, label: String, value: String, baseline: Float) {
            c.drawText(label, MARGIN_X, baseline, coverLabelPaint)
            c.drawText(value, MARGIN_X + 92f, baseline, coverValuePaint)
        }

        fun newPage() {
            finishPage()
            pageNo++
            val info = PdfDocument.PageInfo.Builder(PAGE_W, PAGE_H, pageNo).create()
            val next = doc.startPage(info)
            page = next
            canvas = next.canvas
            next.canvas.drawColor(Color.WHITE)
            y = CONTENT_TOP
            if (pageNo > 1) {
                drawHeader(next.canvas)
            }
        }

        private fun drawHeader(c: Canvas) {
            c.drawText(title, MARGIN_X, 60f, headerTitlePaint)
            c.drawText("读书笔记", PAGE_W - MARGIN_X, 60f, headerRightPaint)
            c.drawRect(MARGIN_X, 74f, PAGE_W - MARGIN_X, 74.8f, rulePaint)
        }

        fun draw(blocks: List<Block>) {
            for (block in blocks) {
                if (block.keepWithNext && CONTENT_BOTTOM - y < block.layout.height + 64f) newPage()
                if (y + block.gapBefore > CONTENT_BOTTOM - 44f) newPage()
                y += block.gapBefore
                var start = 0
                while (start < block.layout.lineCount) {
                    val available = CONTENT_BOTTOM - y
                    val height =
                        block.layout.getLineBottom(block.layout.lineCount - 1) -
                            block.layout.getLineTop(start)
                    if (height <= available) {
                        drawPart(block, start, block.layout.lineCount)
                        y += height
                        if (block.dividerAfter) {
                            canvas?.drawRect(MARGIN_X, y + 5f, PAGE_W - MARGIN_X, y + 5.8f, rulePaint)
                            y += 5.8f
                        }
                        y += block.gapAfter
                        break
                    }
                    val fit = fitting(block.layout, start, available)
                    if (fit <= start) {
                        newPage()
                        continue
                    }
                    drawPart(block, start, fit)
                    y += block.layout.getLineBottom(fit - 1) - block.layout.getLineTop(start)
                    newPage()
                    start = fit
                }
            }
        }

        private fun fitting(layout: StaticLayout, from: Int, available: Float): Int {
            val top = layout.getLineTop(from)
            var last = from
            for (i in from until layout.lineCount) {
                if (layout.getLineBottom(i) - top > available) break
                last = i + 1
            }
            return last
        }

        private fun drawPart(block: Block, from: Int, to: Int) {
            val c = canvas ?: return
            if (to <= from) return
            val top = block.layout.getLineTop(from)
            val height = block.layout.getLineBottom(to - 1) - top
            val x = MARGIN_X + block.indent
            c.save()
            c.clipRect(MARGIN_X, y - 1f, PAGE_W - MARGIN_X, y + height + 1f)
            c.translate(x, y - top)
            block.layout.draw(c)
            c.restore()
            if (block.rule) {
                c.drawRect(MARGIN_X + 4f, y, MARGIN_X + 6.4f, y + height, accentPaint.apply { alpha = 150 })
                accentPaint.alpha = 255
            }
        }

        private fun finishPage() {
            val p = page ?: return
            if (pageNo > 1) {
                p.canvas.drawText(if (code.isEmpty()) "DBOOK" else "NO · $code", MARGIN_X, PAGE_H - 44f, footerPaint)
                p.canvas.drawText("— $pageNo —", PAGE_W / 2f, PAGE_H - 44f, footerCenterPaint)
            }
            doc.finishPage(p)
            page = null
            canvas = null
        }

        fun finish() {
            finishPage()
        }
    }
}
