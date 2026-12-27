// The map: every rectangle is a file, its area is the file's size.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

sealed class Treemap : Control
{
    // Only three colors can lie next to each other in any order and stay distinct for color-blind people. The rest is gray.
    static readonly Color[] Fills = { Color.FromArgb(37, 125, 224), Color.FromArgb(244, 114, 48), Color.FromArgb(0, 184, 148), Color.FromArgb(200, 204, 210) };
    static readonly string[] Legend = { Analysis.Video, Analysis.Games, Analysis.Phones, "Pozostałe" };
    static readonly Color Ink = Color.FromArgb(30, 33, 38), Caption = Color.FromArgb(241, 242, 244);

    struct Cell { public RectangleF Area; public Node Node; public string Type; }

    readonly List<Cell> cells = new List<Cell>();
    readonly List<KeyValuePair<Rectangle, string>> texts = new List<KeyValuePair<Rectangle, string>>(); // drawn straight on the window: on a bitmap they come out bold
    readonly ToolTip tip = new ToolTip { AutoPopDelay = 20000 };
    readonly float scale;
    Node folder, hovered;
    Bitmap picture;

    public Node Selected { get; private set; }
    public event Action SelectionChanged;

    public Treemap(float scale)
    {
        this.scale = scale;
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        BackColor = Color.White;
    }

    public void ShowFolder(Node n)
    {
        folder = n;
        Selected = hovered = null;
        tip.SetToolTip(this, null);
        Redraw();
    }

    void Redraw() { if (picture != null) picture.Dispose(); picture = null; Invalidate(); }
    protected override void OnResize(EventArgs e) { Redraw(); base.OnResize(e); }
    protected override void OnFontChanged(EventArgs e) { Redraw(); base.OnFontChanged(e); }

    protected override void OnPaint(PaintEventArgs e)
    {
        if (folder == null || Width < 20 || Height < 60) return;
        if (picture == null)
        {
            picture = new Bitmap(Width, Height);
            cells.Clear();
            texts.Clear();
            using (Graphics g = Graphics.FromImage(picture))
            {
                g.Clear(Color.White);
                float legend = 28 * scale, x = 8 * scale;
                for (int i = 0; i < Fills.Length; i++)
                {
                    using (var b = new SolidBrush(Fills[i])) g.FillRectangle(b, x, 9 * scale, 11 * scale, 11 * scale);
                    x += 16 * scale;
                    int width = TextRenderer.MeasureText(Legend[i], Font).Width;
                    texts.Add(new KeyValuePair<Rectangle, string>(new Rectangle((int)x, 0, width, (int)legend), Legend[i]));
                    x += width + 12 * scale;
                }
                string path = folder.FullPath;
                Fill(g, folder, new RectangleF(0, legend, Width, Height - legend), Analysis.TypeOfFolder(path), Analysis.Level(path), 0);
            }
        }
        e.Graphics.DrawImageUnscaled(picture, 0, 0);
        foreach (var t in texts) TextRenderer.DrawText(e.Graphics, t.Value, Font, t.Key, Ink, TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding | TextFormatFlags.SingleLine);
        foreach (Cell c in cells)
            if (c.Node == Selected) using (var pen = new Pen(Ink, 3 * scale)) { e.Graphics.DrawRectangle(pen, c.Area.X + 1, c.Area.Y + 1, Math.Max(2, c.Area.Width - 3), Math.Max(2, c.Area.Height - 3)); break; }
    }

    // Squarified layout: rows of rectangles kept as close to squares as possible. Children are sorted from the largest.
    void Fill(Graphics g, Node parent, RectangleF r, string inherited, int level, int depth)
    {
        if (parent.Size == 0) return;
        double k = (double)r.Width * r.Height / parent.Size;
        List<Node> items = parent.Children;
        for (int i = 0; i < items.Count && r.Width >= 1 && r.Height >= 1;)
        {
            double side = Math.Min(r.Width, r.Height), sum = 0, worst = double.MaxValue, first = items[i].Size * k;
            if (first < 1) return; // less than one pixel, and the rest is smaller still
            int end = i;
            for (; end < items.Count; end++)
            {
                double s = items[end].Size * k, total = sum + s;
                if (s <= 0) break;
                double ratio = Math.Max(side * side * first / (total * total), total * total / (side * side * s));
                if (ratio > worst) break;
                worst = ratio;
                sum = total;
            }
            float thick = (float)(sum / side), at = 0;
            bool column = r.Width >= r.Height;
            for (; i < end; i++)
            {
                float len = (float)(items[i].Size * k / thick);
                Draw(g, items[i], column ? new RectangleF(r.X, r.Y + at, thick, len) : new RectangleF(r.X + at, r.Y, len, thick), inherited, level, depth);
                at += len;
            }
            r = column ? new RectangleF(r.X + thick, r.Y, r.Width - thick, r.Height) : new RectangleF(r.X, r.Y + thick, r.Width, r.Height - thick);
        }
    }

    void Draw(Graphics g, Node n, RectangleF r, string inherited, int level, int depth)
    {
        string type = Analysis.TypeOf(n, inherited, level);
        cells.Add(new Cell { Area = r, Node = n, Type = type ?? "Folder" });
        float gap = depth == 0 ? 2 : 1;
        var inner = new RectangleF(r.X, r.Y, r.Width - gap, r.Height - gap);
        if (inner.Width < 1 || inner.Height < 1) return;
        bool titled = inner.Width > 70 * scale && inner.Height > 34 * scale;
        if (n.IsFolder && inner.Width > 4 && inner.Height > 4)
        {
            if (titled && depth < 2)
            {
                float h = 19 * scale;
                using (var b = new SolidBrush(Caption)) g.FillRectangle(b, inner.X, inner.Y, inner.Width, h);
                Title(n, new RectangleF(inner.X, inner.Y, inner.Width, h));
                inner = new RectangleF(inner.X, inner.Y + h, inner.Width, inner.Height - h);
            }
            Fill(g, n, inner, type, level + 1, depth + 1);
            return;
        }
        int fill = Array.IndexOf(Legend, type);
        using (var b = new SolidBrush(Fills[fill < 0 ? 3 : fill])) g.FillRectangle(b, inner);
        if (titled) Title(n, new RectangleF(inner.X, inner.Y, inner.Width, 20 * scale));
    }

    void Title(Node n, RectangleF r)
    {
        texts.Add(new KeyValuePair<Rectangle, string>(Rectangle.Round(RectangleF.Inflate(r, -4 * scale, 0)), n.Name + "  " + Files.Format(n.Size)));
    }

    Cell Find(Point p) { return cells.FindLast(c => c.Area.Contains(p)); } // the deepest one was added last

    protected override void OnMouseMove(MouseEventArgs e)
    {
        Cell c = Find(e.Location);
        if (c.Node != hovered)
        {
            hovered = c.Node;
            tip.SetToolTip(this, c.Node == null ? null : c.Node.FullPath + "\n" + Files.Format(c.Node.Size) + ", " + c.Type);
        }
        base.OnMouseMove(e);
    }

    protected override void OnMouseDown(MouseEventArgs e)
    {
        Selected = Find(e.Location).Node;
        Invalidate();
        if (SelectionChanged != null) SelectionChanged();
        base.OnMouseDown(e);
    }

    protected override void Dispose(bool disposing) { if (disposing) { tip.Dispose(); if (picture != null) picture.Dispose(); } base.Dispose(disposing); }
}
