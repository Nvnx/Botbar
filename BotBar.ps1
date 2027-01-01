# BotBar - a notch at the top (or a side or corner) of the screen showing the status of every Claude Code (and Codex) session.
# Reads the per-session status files Claude Code keeps in ~/.claude/sessions (no hooks needed), plus
# the ones CodexHook.ps1 writes for Codex once "Track Codex sessions" is ticked, plus any that other
# agents' hooks put in ~/.botbar/sessions (the format is in docs/other-agents.md).
# Hover to expand, click a session to open it (desktop app) or focus its terminal (CLI), drag to move, right-click for settings.
#
# Required Notice: Copyright 2026 Nvnx (https://github.com/Nvnx/Botbar)
# License: PolyForm Noncommercial 1.0.0, https://polyformproject.org/licenses/noncommercial/1.0.0

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
namespace BotBar {
    public static class Native {
        [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
        [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
        [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);
        [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
        [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr hWnd, StringBuilder name, int max);
        [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
        [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int cmd);
        [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
        [DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int pid);
        [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hWnd, int attr, ref int value, int size);
        [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);

        delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
        [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc callback, IntPtr lParam);
        [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hWnd);
        [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr hWnd);
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hWnd, out int pid);
        [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr hWnd, int attr, out int value, int size);

        [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr hWnd, uint which);

        // True when a taskbar is in front of this window.
        public static bool UnderTaskbar(IntPtr hWnd) {
            var name = new StringBuilder(64);
            int left = 5000;   // windows can change places meanwhile, so the walk needn't end by itself
            for (IntPtr h = GetWindow(hWnd, 3); h != IntPtr.Zero && left-- > 0; h = GetWindow(h, 3)) {   // GW_HWNDPREV
                if (!IsWindowVisible(h)) continue;
                GetClassName(h, name, 64);
                string c = name.ToString();
                if (c == "Shell_TrayWnd" || c == "Shell_SecondaryTrayWnd") return true;
            }
            return false;
        }

        public class WindowInfo {
            public string Class;
            public int Left, Top, Right, Bottom;
            public bool Foreground, Topmost, Maximized, Overlay;
        }

        // Every window on show, front to back, leaving out those of one process (BotBar's own).
        public static WindowInfo[] GetWindows(int exceptPid) {
            var list = new System.Collections.Generic.List<WindowInfo>();
            IntPtr front = GetForegroundWindow();
            EnumWindows((h, l) => {
                int pid, cloaked; RECT r;
                if (!IsWindowVisible(h) || IsIconic(h)) return true;
                GetWindowThreadProcessId(h, out pid);
                if (pid == exceptPid) return true;
                // Cloaked: on another virtual desktop, or a suspended Store app
                if (DwmGetWindowAttribute(h, 14, out cloaked, 4) == 0 && cloaked != 0) return true;
                if (!GetWindowRect(h, out r)) return true;
                int style = GetWindowLong(h, -16), ex = GetWindowLong(h, -20);
                var name = new StringBuilder(64);
                GetClassName(h, name, 64);
                list.Add(new WindowInfo {
                    Class = name.ToString(), Left = r.Left, Top = r.Top, Right = r.Right, Bottom = r.Bottom,
                    Foreground = h == front,
                    Topmost = (ex & 0x8) != 0,
                    Maximized = IsZoomed(h) && (style & 0xC00000) == 0xC00000,   // with a title bar
                    // Click-through, never activated, or a layered tool window: something drawn over
                    // the screen, such as a game overlay, rather than an app
                    Overlay = (ex & 0x20) != 0 || (ex & 0x8000000) != 0 || (ex & 0x80080) == 0x80080
                });
                return true;
            }, IntPtr.Zero);
            return list.ToArray();
        }
    }

    public static class Synth {
        // A soft bell chime as an in-memory WAV: each note starts at its own time and rings out.
        public static MemoryStream Chime(double[] notes, double[] starts, double ring, double seconds, double volume) {
            const int rate = 44100;
            int n = (int)(rate * seconds);
            var mix = new double[n];
            for (int k = 0; k < notes.Length; k++) {
                int first = (int)(starts[k] * rate);
                for (int i = first; i < n; i++) {
                    double t = (i - first) / (double)rate;
                    double attack = Math.Min(1.0, t / 0.006);
                    double w = 2 * Math.PI * notes[k] * t;
                    mix[i] += attack * (Math.Exp(-t / ring) * Math.Sin(w)
                                      + 0.30 * Math.Exp(-t / (ring * 0.45)) * Math.Sin(2 * w)
                                      + 0.10 * Math.Exp(-t / (ring * 0.25)) * Math.Sin(3.01 * w));
                }
            }
            var ms = new MemoryStream();
            var bw = new BinaryWriter(ms);
            bw.Write(Encoding.ASCII.GetBytes("RIFF")); bw.Write(36 + n * 2); bw.Write(Encoding.ASCII.GetBytes("WAVEfmt "));
            bw.Write(16); bw.Write((short)1); bw.Write((short)1); bw.Write(rate); bw.Write(rate * 2); bw.Write((short)2); bw.Write((short)16);
            bw.Write(Encoding.ASCII.GetBytes("data")); bw.Write(n * 2);
            int tail = rate / 20;
            for (int i = 0; i < n; i++) {
                double fade = i > n - tail ? (n - i) / (double)tail : 1.0;
                double v = Math.Max(-1.0, Math.Min(1.0, mix[i] * volume * fade));
                bw.Write((short)(v * 32767));
            }
            bw.Flush();
            ms.Position = 0;
            return ms;
        }
    }

    // A value drawn towards a target by a critically damped spring: it keeps its momentum when the
    // target changes, and settles without bouncing. A higher rate is quicker.
    public struct Spring {
        public double X, V;
        public void Set(double x) { X = x; V = 0; }
        public void Step(double to, double rate, double dt) {
            double d = X - to, k = (V + rate * d) * dt, e = Math.Exp(-rate * dt);
            X = to + (d + k) * e;
            V = (V - rate * k) * e;
        }
        // Drops any speed that would carry it past the target.
        public void Tame(double to, double rate) {
            double d = X - to;
            if (d * (V + rate * d) < 0) V = -rate * d;
        }
    }

    // The notch in a corner of the screen bends round it: half along the top (or bottom), half down the
    // side. These three do that when Corner is TopLeft, TopRight, BottomLeft or BottomRight, and are
    // an ordinary StackPanel, DockPanel and Border when it is empty.

    // The dots. They read from left to right along the bend, the middle one of an odd number in the corner.
    public class Bend : StackPanel {
        string corner = "";
        public string Corner { get { return corner; } set { corner = value; InvalidateMeasure(); } }
        // In the taskbar: a plain row, which the lists open above from the same corner.
        bool flat;
        public bool Flat { get { return flat; } set { flat = value; InvalidateMeasure(); } }
        // In the taskbar: a pile right in the corner instead of a row.
        bool heap;
        public bool Heap { get { return heap; } set { if (heap != value) { heap = value; InvalidateMeasure(); } } }
        public double Round { get; private set; }    // the radius of the shape around the pile
        // Where the middles of 1 to 8 dots go, across and up from the corner. They fill a quarter circle, from
        // the top down and from left to right, as close together as they can be and still be told apart.
        static readonly double[][] places = {
            new double[] { 9, 9 },
            new double[] { 9, 17.5,  17.5, 9 },
            new double[] { 9, 20.5,  9, 9,  20.5, 9 },
            new double[] { 9, 24.5,  19, 19,  9, 9,  24.5, 9 },
            new double[] { 11, 28.5,  20.5, 20.5,  9, 17,  28.5, 11,  17, 9 },
            new double[] { 14.5, 31,  21.5, 21.5,  9, 20.5,  31, 14.5,  9, 9,  20.5, 9 },
            new double[] { 9, 32.5,  20, 28,  9, 20.5,  28, 20,  9, 9,  20.5, 9,  32.5, 9 },
            new double[] { 9, 32,  20.5, 31.3,  9, 20.5,  20.2, 20.2,  31.3, 20.5,  9, 9,  20.5, 9,  32, 9 }
        };
        // Null for the counts, which are wider than a dot: those go on top of each other.
        double[] Places {
            get {
                int n = InternalChildren.Count;
                if (n == 0 || n > places.Length) return null;
                foreach (UIElement c in InternalChildren) if (c is Panel) return null;
                return places[n - 1];
            }
        }
        const double Line = 14;   // the height of one count

        Size MeasureHeap() {
            foreach (UIElement c in InternalChildren) c.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
            double[] at = Places;
            Size s;
            if (at != null) {
                double far = 0;
                for (int i = 0; i < at.Length; i += 2) far = Math.Max(far, Math.Sqrt(at[i] * at[i] + at[i + 1] * at[i + 1]));
                Round = Math.Ceiling(far + 8.5);
                s = new Size(Round, Round);
            } else {
                double wide = 0;
                foreach (UIElement c in InternalChildren) wide = Math.Max(wide, c.DesiredSize.Width);
                s = new Size(wide + 6, InternalChildren.Count * Line + 6);
                Round = Math.Min(18, s.Height);
            }
            Column = 0; Row = s.Height;
            return s;
        }

        Size ArrangeHeap(Size size) {
            double[] at = Places;
            for (int i = 0; i < InternalChildren.Count; i++) {
                UIElement c = InternalChildren[i]; Size d = c.DesiredSize;
                if (at != null) c.Arrange(new Rect(at[2 * i] - d.Width / 2, size.Height - at[2 * i + 1] - d.Height / 2, d.Width, d.Height));
                else c.Arrange(new Rect(0, 3 + (i + 0.5) * Line - d.Height / 2, d.Width, d.Height));
            }
            return size;
        }
        public double Column { get; private set; }   // how wide the part down the side is
        public double Row { get; private set; }      // how high the part along the top or bottom is

        // The dots of one half, from the corner outwards, or the one in the corner itself.
        List<UIElement> Part(bool side) {
            var part = new List<UIElement>();
            int n = InternalChildren.Count, half = n / 2;
            if (side == corner.EndsWith("Left")) for (int i = half - 1; i >= 0; i--) part.Add(InternalChildren[i]);
            else for (int i = n - half; i < n; i++) part.Add(InternalChildren[i]);
            return part;
        }
        // A single dot has nothing to bend: it gets a plain round corner.
        public bool Bent { get { return !flat && InternalChildren.Count > 1; } }
        // How far from the edge along the top or bottom the lists start: next to a single dot, not below it.
        public double Beside { get { return Bent || flat ? Row : 0; } }
        // With no dot in the corner the two next to it move in, or they would sit further apart than the rest.
        // The most when they are the only two, to keep that shape compact.
        double Pull { get { return !Bent || Middle != null || Column > 16 || Row > 18 ? 0 : InternalChildren.Count == 2 ? 4 : 2; } }
        UIElement Middle { get { int n = InternalChildren.Count; return n % 2 == 1 ? InternalChildren[n / 2] : null; } }

        protected override Size MeasureOverride(Size room) {
            if (corner == "") return base.MeasureOverride(room);
            if (flat && heap) return MeasureHeap();
            if (flat) { Size s = base.MeasureOverride(room); Column = 0; Row = s.Height; return s; }
            foreach (UIElement c in InternalChildren) c.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
            double along = 0, down = 0;
            Column = Row = 16;   // the space one dot takes
            if (Middle != null) { Column = Math.Max(Column, Middle.DesiredSize.Width); Row = Math.Max(Row, Middle.DesiredSize.Height); }
            foreach (var c in Part(true)) { Column = Math.Max(Column, c.DesiredSize.Width); down += c.DesiredSize.Height; }
            foreach (var c in Part(false)) { Row = Math.Max(Row, c.DesiredSize.Height); along += c.DesiredSize.Width; }
            return new Size(Column + along - Pull, Row + down - Pull);
        }

        protected override Size ArrangeOverride(Size size) {
            if (flat && heap) return ArrangeHeap(size);
            if (corner == "" || flat) return base.ArrangeOverride(size);
            double x = Column - Pull, y = Row - Pull;
            if (Middle != null) Put(Middle, 0, 0, Column, Row, size);
            foreach (var c in Part(false)) { Put(c, x, 0, c.DesiredSize.Width, Row, size); x += c.DesiredSize.Width; }
            foreach (var c in Part(true)) { Put(c, 0, y, Column, c.DesiredSize.Height, size); y += c.DesiredSize.Height; }
            return size;
        }

        // Measured from the corner, whichever one it is.
        void Put(UIElement c, double x, double y, double w, double h, Size size) {
            c.Arrange(new Rect(corner.EndsWith("Right") ? size.Width - x - w : x, corner.StartsWith("Bottom") ? size.Height - y - h : y, w, h));
        }
    }

    // The dots and the lists. In a corner the lists open inside the bend, and take the place of the dots
    // as Over goes from 0 to 1.
    public class Body : DockPanel {
        public static readonly DependencyProperty OverProperty = DependencyProperty.Register("Over", typeof(double), typeof(Body),
            new FrameworkPropertyMetadata(0.0, FrameworkPropertyMetadataOptions.AffectsMeasure | FrameworkPropertyMetadataOptions.AffectsArrange));
        public double Over { get { return (double)GetValue(OverProperty); } set { SetValue(OverProperty, value); } }
        string corner = "";
        public string Corner { get { return corner; } set { corner = value; InvalidateMeasure(); } }

        protected override Size MeasureOverride(Size room) {
            if (corner == "") return base.MeasureOverride(room);
            var endless = new Size(double.PositiveInfinity, double.PositiveInfinity);
            var bend = (Bend)InternalChildren[0]; var lists = InternalChildren[1];
            bend.Measure(endless); lists.Measure(endless);
            return new Size(Math.Max(bend.DesiredSize.Width, (1 - Over) * bend.Column + lists.DesiredSize.Width),
                            Math.Max(bend.DesiredSize.Height, (1 - Over) * bend.Beside + lists.DesiredSize.Height));
        }

        protected override Size ArrangeOverride(Size size) {
            var skin = Parent as Skin;
            if (corner == "") { if (skin != null) { skin.Cut(0, 0); skin.Round(0); } return base.ArrangeOverride(size); }
            bool right = corner.EndsWith("Right"), low = corner.StartsWith("Bottom");
            var bend = (Bend)InternalChildren[0]; var lists = InternalChildren[1];
            Size b = bend.DesiredSize, l = lists.DesiredSize;
            bend.Arrange(new Rect(right ? size.Width - b.Width : 0, low ? size.Height - b.Height : 0, b.Width, b.Height));
            double x = (1 - Over) * bend.Column, y = (1 - Over) * bend.Beside;
            lists.Arrange(new Rect(right ? 0 : x, low ? 0 : y, Math.Max(0, size.Width - x), Math.Max(0, size.Height - y)));
            // The quarter circle round a pile of dots is too round for a list: it changes as one opens.
            if (skin != null) skin.Round(bend.Flat && bend.Heap ? bend.Round + (24 - bend.Round) * Math.Min(1, l.Height / 40) : 0);
            if (skin != null && !bend.Bent) skin.Cut(0, 0);
            else if (skin != null) {
                // Both halves thicken with the lists until they fill the inside of the bend.
                double end = right ? skin.Padding.Left : skin.Padding.Right, inner = Skin.Inner(right ? skin.Padding.Right : skin.Padding.Left);
                skin.Cut(size.Width + end - Math.Max(bend.Column + inner, x + l.Width + Math.Min(l.Width, end)),
                         size.Height + end - Math.Max(bend.Row + inner, y + l.Height + Math.Min(l.Height, end)));
            }
            return size;
        }
    }

    // The black shape: a rounded box with a piece cut out of the corner facing the middle of the screen.
    public class Skin : Border {
        string corner = "";
        public string Corner { get { return corner; } set { if (corner != value) { corner = value; InvalidateVisual(); } } }
        public double CutX { get; private set; }
        public double CutY { get; private set; }
        public void Cut(double x, double y) {
            x = Math.Max(0, x); y = Math.Max(0, y);
            if (Math.Abs(x - CutX) < 0.01 && Math.Abs(y - CutY) < 0.01) return;
            CutX = x; CutY = y; InvalidateVisual();
        }

        // The radius of the corner facing the middle of the screen, where it isn't the one from CornerRadius. 0 when it is.
        double round;
        public double Rounded { get { return round; } }
        public void Round(double radius) {
            if (Math.Abs(radius - round) < 0.01) return;
            round = radius; InvalidateVisual();
        }

        // Space on the inside of the bend, given the space at the edge of the screen: 3 for 5, and 1 for 2 when dimmed.
        // Small, so that the dip in the bend is deep.
        public static double Inner(double outer) { return Math.Round((2 * outer - 1) / 3); }

        // True in the cut out piece, further than this from the shape.
        public bool InCut(Point p, double slack) {
            if (corner == "") return false;
            double x = corner.EndsWith("Right") ? ActualWidth - p.X : p.X, y = corner.StartsWith("Bottom") ? ActualHeight - p.Y : p.Y;
            return x > ActualWidth - CutX + slack && y > ActualHeight - CutY + slack;
        }

        protected override void OnRender(DrawingContext dc) {
            if (round > 0 && ActualWidth > 0 && ActualHeight > 0) {   // in the bottom left corner only
                double reach = Math.Min(round, Math.Min(ActualWidth, ActualHeight));
                var box = new RectangleGeometry(new Rect(-reach, 0, ActualWidth + reach, ActualHeight + reach), reach, reach);
                dc.DrawGeometry(Background, null, new CombinedGeometry(GeometryCombineMode.Intersect, box, new RectangleGeometry(new Rect(0, 0, ActualWidth, ActualHeight))));
                return;
            }
            if (corner == "" || CutX <= 0 || CutY <= 0) { base.OnRender(dc); return; }
            bool right = corner.EndsWith("Right"), low = corner.StartsWith("Bottom");
            double line = BorderBrush == null ? 0 : BorderThickness.Left;
            double w = ActualWidth - line, h = ActualHeight - line, a = w - CutX, b = h - CutY;
            if (a <= 0 || b <= 0) { base.OnRender(dc); return; }
            // Worked out for the top left and mirrored for the others: the radius in the corner of the
            // screen, at the end along the top, on the inside, and at the end down the side.
            CornerRadius c = CornerRadius;
            double[] q = { c.TopLeft, c.TopRight, c.BottomRight, c.BottomLeft };
            int first = right ? (low ? 2 : 1) : (low ? 3 : 0);
            double outer = q[first], top = q[first ^ 1], inside = q[first ^ 2], side = q[first ^ 3];
            outer = Math.Min(outer, Math.Min(a, b) / 2); top = Math.Min(top, b / 2); side = Math.Min(side, a / 2);
            double hollow = Math.Min(14, Math.Min(CutX, CutY) / 2);
            // Each end curves over its whole thickness, even where it is too short for a round curve.
            double thick1 = Math.Max(0, Math.Min(inside, b - top)), long1 = Math.Max(0, Math.Min(thick1, CutX - hollow));
            double thick2 = Math.Max(0, Math.Min(inside, a - side)), long2 = Math.Max(0, Math.Min(thick2, CutY - hollow));
            var bent = new StreamGeometry();
            using (var g = bent.Open()) {
                g.BeginFigure(new Point(outer, 0), true, true);
                g.LineTo(new Point(w - top, 0), true, false); Arc(g, w, top, top, top, true);
                g.LineTo(new Point(w, b - thick1), true, false); Arc(g, w - long1, b, long1, thick1, true);
                g.LineTo(new Point(a + hollow, b), true, false); Arc(g, a, b + hollow, hollow, hollow, false);
                g.LineTo(new Point(a, h - long2), true, false); Arc(g, a - thick2, h, thick2, long2, true);
                g.LineTo(new Point(side, h), true, false); Arc(g, 0, h - side, side, side, true);
                g.LineTo(new Point(0, outer), true, false); Arc(g, outer, 0, outer, outer, true);
            }
            Geometry shape = bent;
            // Nearly filled in: the round corner of the whole box shows through.
            if (CutX < inside || CutY < inside)
                shape = new CombinedGeometry(GeometryCombineMode.Intersect, bent, new RectangleGeometry(new Rect(-w, -h, 2 * w, 2 * h), inside, inside));
            dc.PushTransform(new MatrixTransform(right ? -1 : 1, 0, 0, low ? -1 : 1, right ? w + line / 2 : line / 2, low ? h + line / 2 : line / 2));
            dc.DrawGeometry(Background, line > 0 ? new Pen(BorderBrush, line) : null, shape);
            dc.Pop();
        }

        static void Arc(StreamGeometryContext g, double x, double y, double across, double down, bool outwards) {
            if (across > 0 && down > 0) g.ArcTo(new Point(x, y), new Size(across, down), 0, false, outwards ? SweepDirection.Clockwise : SweepDirection.Counterclockwise, true, false);
        }
    }

    // One row of the right-click menu. Kind says what is at its right end: a Switch, a Choice (ticked when
    // it is the current one), a Drop (a field with the current choice, whose list drops down from it) or
    // nothing. A Label is a small heading.
    public class MenuRow : MenuItem {
        static MenuRow() {
            IsSubmenuOpenProperty.OverrideMetadata(typeof(MenuRow), new FrameworkPropertyMetadata(false, null, CoerceOpen));
        }
        // Submenus open when the mouse rests on them. A Drop would cover the rows below it that way, so
        // it opens only when clicked or with the keyboard.
        bool asked;
        static object CoerceOpen(DependencyObject d, object open) {
            var row = (MenuRow)d;
            return (bool)open && row.IsLoaded && (row.Kind != "Drop" || row.asked || row.IsSubmenuOpen);
        }
        protected override void OnMouseLeftButtonDown(System.Windows.Input.MouseButtonEventArgs e) {
            if (Kind == "Drop" && new Rect(RenderSize).Contains(e.GetPosition(this))) {
                asked = true;
                SetCurrentValue(IsSubmenuOpenProperty, !IsSubmenuOpen);
                asked = false;
                e.Handled = true;
            } else base.OnMouseLeftButtonDown(e);
        }
        protected override void OnMouseLeftButtonUp(System.Windows.Input.MouseButtonEventArgs e) {
            if (Kind == "Drop") e.Handled = true; else base.OnMouseLeftButtonUp(e);
        }
        public static readonly DependencyProperty KindProperty = DependencyProperty.Register("Kind", typeof(string), typeof(MenuRow), new PropertyMetadata(""));
        public static readonly DependencyProperty GlyphProperty = DependencyProperty.Register("Glyph", typeof(string), typeof(MenuRow), new PropertyMetadata(""));
        public static readonly DependencyProperty ValueProperty = DependencyProperty.Register("Value", typeof(string), typeof(MenuRow), new PropertyMetadata(""));
        public Slider Slider;   // in this row: the arrow keys move it, as they would otherwise leave the submenu
        protected override void OnKeyDown(System.Windows.Input.KeyEventArgs e) {
            if (Slider != null && (e.Key == System.Windows.Input.Key.Left || e.Key == System.Windows.Input.Key.Right)) {
                Slider.Value += e.Key == System.Windows.Input.Key.Left ? -5 : 5;
                e.Handled = true;
            } else { asked = true; base.OnKeyDown(e); asked = false; }
        }
        public string Kind { get { return (string)GetValue(KindProperty); } set { SetValue(KindProperty, value); } }
        public string Glyph { get { return (string)GetValue(GlyphProperty); } set { SetValue(GlyphProperty, value); } }   // an icon
        public string Value { get { return (string)GetValue(ValueProperty); } set { SetValue(ValueProperty, value); } }   // the current setting, in grey
    }

    // A slider that can be grabbed anywhere along its length, and moved with the mouse wheel.
    public class Dial : Slider {
        bool held;
        void MoveTo(double x) {
            const double thumb = 14;
            Value = Math.Round(Minimum + (Maximum - Minimum) * Math.Max(0, Math.Min(1, (x - thumb / 2) / (ActualWidth - thumb))));
        }
        protected override void OnPreviewMouseLeftButtonDown(System.Windows.Input.MouseButtonEventArgs e) {
            held = true; CaptureMouse(); MoveTo(e.GetPosition(this).X); e.Handled = true;
        }
        protected override void OnPreviewMouseMove(System.Windows.Input.MouseEventArgs e) {
            if (e.LeftButton != System.Windows.Input.MouseButtonState.Pressed) held = false;
            if (held) { MoveTo(e.GetPosition(this).X); e.Handled = true; }
        }
        protected override void OnPreviewMouseLeftButtonUp(System.Windows.Input.MouseButtonEventArgs e) {
            held = false;
            if (IsMouseCaptured) ReleaseMouseCapture();
            e.Handled = true;
        }
        protected override void OnMouseWheel(System.Windows.Input.MouseWheelEventArgs e) { Value += e.Delta > 0 ? 5 : -5; e.Handled = true; }
    }

    // A pill in a small click-through window of its own, moved on every frame. It stands in for the
    // notch while that is dragged, and a second one marks where it will land. Moving the notch's own
    // window doesn't work for this: its contents and its position reach the screen separately, so
    // changing both at once flickers. The window waits off-screen, already drawn, when not in use.
    // Positions are the pill's centre in screen pixels; sizes are in WPF units.
    public class Floater {
        [StructLayout(LayoutKind.Sequential)] struct POINT { public int X, Y; }
        [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT p);
        [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
        [DllImport("user32.dll")] static extern int GetSystemMetrics(int index);
        enum Stage { Parked, Drawing, Placed, Moving, Leaving }

        readonly Window window; readonly Skin pill; readonly FrameworkElement face; readonly IntPtr hwnd;
        Spring x, y, w, h, cutX, cutY, alpha, faceAlpha;
        readonly Spring[] r = new Spring[4];
        readonly double[] toR = new double[4];
        double toX, toY, toW, toH, toCutX, toCutY, toAlpha, rate, scale = 1, grabX, grabY, landing;
        bool follow, land, held;
        POINT cursor, seen;
        Stage stage; int frames; TimeSpan last;

        public Floater Behind;              // comes to the front just behind this one

        public event EventHandler Lifted;   // on screen: what it stands in for can be hidden
        public event EventHandler Moved;    // the cursor moved while the mouse button is held
        public event EventHandler Dropped;  // the mouse button came up
        public event EventHandler Landed;   // in place: what it stands in for can be shown

        public Floater(Window window, Skin pill, FrameworkElement face) {
            this.window = window; this.pill = pill; this.face = face;
            hwnd = new WindowInteropHelper(window).EnsureHandle();
            // WS_EX_TRANSPARENT, WS_EX_TOOLWINDOW, WS_EX_NOACTIVATE
            Native.SetWindowLong(hwnd, -20, Native.GetWindowLong(hwnd, -20) | 0x20 | 0x80 | 0x8000000);
            window.Show();
            Park();
        }

        public bool Active { get { return stage != Stage.Parked; } }
        public double X { get { return x.X; } }
        public double Y { get { return y.X; } }

        // Appear at once, in this place and shape.
        public void Lift(double cx, double cy, double width, double height, CornerRadius radius, string corner, Point cut, double startAlpha, double dpi) {
            scale = dpi;
            x.Set(cx); y.Set(cy); w.Set(width); h.Set(height); alpha.Set(startAlpha); faceAlpha.Set(0);
            Shape(width, height, radius, corner, cut);
            cutX.Set(toCutX); cutY.Set(toCutY);
            for (int i = 0; i < 4; i++) r[i].Set(toR[i]);
            Aim(cx, cy, 30);
            toAlpha = 1; land = held = false;
            // Room for the pill either way round
            window.Width = window.Height = 2 * Math.Ceiling(Math.Max(300, Math.Max(width, height) + 8) / 2);
            if (stage == Stage.Parked) CompositionTarget.Rendering += Frame;
            stage = Stage.Drawing; frames = 0; last = TimeSpan.Zero;
            Draw();
        }

        // Watch the cursor and the mouse button until it is let go. Asking on every frame is steadier
        // than mouse events, which wait behind the drawing and stop if the window loses the mouse.
        public void Hold() { held = true; seen.X = int.MinValue; }

        public int CursorX { get { return cursor.X; } }
        public int CursorY { get { return cursor.Y; } }

        static bool ButtonDown() {
            return (GetAsyncKeyState(GetSystemMetrics(23) != 0 ? 2 : 1) & 0x8000) != 0;   // SM_SWAPBUTTON
        }

        // The size and corners to change into, and in a corner of the screen the piece to cut out.
        public void Shape(double width, double height, CornerRadius radius, string corner, Point cut) {
            // Bending round another corner starts again from a whole box.
            if (corner != "" && corner != pill.Corner) { pill.Corner = corner; cutX.Set(0); cutY.Set(0); }
            toCutX = cut.X; toCutY = cut.Y;
            toW = width; toH = height;
            toR[0] = radius.TopLeft; toR[1] = radius.TopRight; toR[2] = radius.BottomRight; toR[3] = radius.BottomLeft;
        }

        // Fades the dots in again, for when they have been laid out the other way.
        public void Refresh() { faceAlpha.Set(0); }

        // Stay under the cursor, held at this point of the pill (fractions of its size from the centre).
        public void Follow(double fromX, double fromY, double quickness) { follow = true; grabX = fromX; grabY = fromY; rate = quickness; }

        public void Aim(double cx, double cy, double quickness) { follow = false; toX = cx; toY = cy; rate = quickness; }

        // Go here, then hand back.
        public void Land(double cx, double cy, double quickness) {
            Aim(cx, cy, quickness);
            x.Tame(cx, quickness); y.Tame(cy, quickness);
            land = true; landing = 0;
        }

        public void Fade() { toAlpha = 0; }

        // Fade in here, or slide over from where it is already showing.
        public void Glide(double cx, double cy, double width, double height, CornerRadius radius, string corner, Point cut, double dpi) {
            if (stage == Stage.Parked) { Lift(cx, cy, width, height, radius, corner, cut, 0, dpi); return; }
            Shape(width, height, radius, corner, cut); Aim(cx, cy, 30); toAlpha = 1;
        }

        public void Park() {
            if (stage != Stage.Parked) CompositionTarget.Rendering -= Frame;
            stage = Stage.Parked;
            Native.SetWindowPos(hwnd, IntPtr.Zero, -32000, -32000, 0, 0, 0x15);   // NOSIZE | NOZORDER | NOACTIVATE
        }

        void Draw() {
            pill.Cut(cutX.X < 0.2 ? 0 : cutX.X, cutY.X < 0.2 ? 0 : cutY.X);
            pill.Width = Math.Max(0, w.X); pill.Height = Math.Max(0, h.X);
            pill.CornerRadius = new CornerRadius(Math.Max(0, r[0].X), Math.Max(0, r[1].X), Math.Max(0, r[2].X), Math.Max(0, r[3].X));
            pill.Opacity = Math.Max(0, Math.Min(1, alpha.X));
            if (face != null) face.Opacity = Math.Max(0, Math.Min(1, faceAlpha.X));
        }

        void Place(bool toFront) {
            int left = (int)Math.Round(x.X - window.Width * scale / 2), top = (int)Math.Round(y.X - window.Height * scale / 2);
            // NOSIZE | NOACTIVATE, and NOZORDER unless it has to come above the notch and the taskbar (HWND_TOPMOST)
            Native.SetWindowPos(hwnd, !toFront ? IntPtr.Zero : Behind != null ? Behind.hwnd : new IntPtr(-1), left, top, 0, 0, toFront ? 0x11u : 0x15u);
        }

        void Frame(object sender, EventArgs e) {
            TimeSpan now = ((RenderingEventArgs)e).RenderingTime;
            if (now == last) return;   // raised more than once for the same frame
            double dt = last == TimeSpan.Zero ? 1 / 60.0 : Math.Min(0.05, (now - last).TotalSeconds);
            last = now;
            frames++;
            if (held) {
                POINT p;
                if (GetCursorPos(out p)) cursor = p;   // fails while the PC is locked or asks for admin rights
                if (!ButtonDown()) { held = false; if (Dropped != null) Dropped(this, EventArgs.Empty); }
            }
            // A window's contents show a frame or two after they change, hence the short waits.
            if (stage == Stage.Drawing) {
                if (frames >= 2) { stage = Stage.Placed; frames = 0; Place(true); }
                return;
            }
            if (stage == Stage.Placed) {
                if (frames < 3) return;
                stage = Stage.Moving;
                if (Lifted != null) Lifted(this, EventArgs.Empty);
            }
            if (stage == Stage.Leaving) { if (frames >= 4) Park(); return; }

            if (held && (cursor.X != seen.X || cursor.Y != seen.Y)) {
                seen = cursor;
                if (Moved != null) Moved(this, EventArgs.Empty);
            }
            if (follow) { toX = cursor.X - grabX * toW * scale; toY = cursor.Y - grabY * toH * scale; }
            x.Step(toX, rate, dt); y.Step(toY, rate, dt);
            w.Step(toW, 26, dt); h.Step(toH, 26, dt);
            cutX.Step(toCutX, 26, dt); cutY.Step(toCutY, 26, dt);
            for (int i = 0; i < 4; i++) r[i].Step(toR[i], 26, dt);
            alpha.Step(toAlpha, 24, dt); faceAlpha.Step(1, 22, dt);

            if (land) {
                landing += dt;
                bool there = Math.Abs(x.X - toX) < 0.6 && Math.Abs(y.X - toY) < 0.6 && Math.Abs(w.X - toW) < 0.4 && Math.Abs(h.X - toH) < 0.4 &&
                             Math.Abs(cutX.X - toCutX) < 0.4 && Math.Abs(cutY.X - toCutY) < 0.4;
                if (there || landing > 0.9) {
                    x.Set(toX); y.Set(toY); w.Set(toW); h.Set(toH); cutX.Set(toCutX); cutY.Set(toCutY); faceAlpha.Set(1);
                    for (int i = 0; i < 4; i++) r[i].Set(toR[i]);
                    Draw(); Place(false);
                    land = false; stage = Stage.Leaving; frames = 0;
                    if (Landed != null) Landed(this, EventArgs.Empty);
                    return;
                }
            }
            Draw(); Place(false);
            if (toAlpha == 0 && alpha.X < 0.01) Park();
        }
    }
}
'@ -ReferencedAssemblies PresentationFramework, PresentationCore, WindowsBase, System.Xaml

# The release version. build-exe.ps1 stamps it on the exe; tag GitHub releases to match (v1.2.0).
$version = '1.2.0'

$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, 'BotBar.SingleInstance', [ref]$createdNew)
if (-not $createdNew) { exit }

# BOTBAR_SESSIONS, BOTBAR_CODEX_SESSIONS and BOTBAR_AGENT_SESSIONS point the bar at other folders, for
# testing with fake session files.
$sessionDir = if ($env:BOTBAR_SESSIONS) { $env:BOTBAR_SESSIONS } else { Join-Path $env:USERPROFILE '.claude\sessions' }
# Codex keeps no status files of its own; CodexHook.ps1 writes them here once its hooks are installed.
$codexHome       = Join-Path $env:USERPROFILE '.codex'
$codexSessionDir = if ($env:BOTBAR_CODEX_SESSIONS) { $env:BOTBAR_CODEX_SESSIONS } else { Join-Path $codexHome 'botbar-sessions' }
# Any other agent can show up by keeping status files here; docs/other-agents.md describes the format.
$agentSessionDir = if ($env:BOTBAR_AGENT_SESSIONS) { $env:BOTBAR_AGENT_SESSIONS } else { Join-Path $env:USERPROFILE '.botbar\sessions' }
$codexHooksFile  = Join-Path $codexHome 'hooks.json'
$codexHookScript = Join-Path $codexHome 'botbar\codex-hook.ps1'
# Sysnative reaches the real 64-bit wsl.exe should BotBar ever run in 32-bit PowerShell.
$wslExe = @("$env:windir\Sysnative\wsl.exe", "$env:windir\System32\wsl.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
$aliveSeconds = 7     # how often each session's process is checked to see whether it is still running
$wslSeconds   = 3     # how often running WSL distros are polled for session files
$order  = 'waiting', 'busy', 'done'
$colors = @{ waiting = '#FFB020'; busy = '#4DA3FF'; done = '#3DDC84'; seen = '#5E9C7A' }
$alertSeconds = 6
$maxDots = 8          # above this many sessions the notch shows counts instead of one dot each
$maxAlerts = 8        # the most sessions an alert lists, so that it fits on any screen
$windowWidth = 520
$windowHeight = 900   # less on a screen shorter than this

# --- Settings (changed from the right-click menu, saved next to the script) ---
$settingsPath = Join-Path $PSScriptRoot 'BotBar.settings.json'
$startupLink  = Join-Path ([Environment]::GetFolderPath('Startup', 'Create')) 'BotBar.lnk'
$settings = @{
    Monitor = ''; Position = 'Center'; Offset = 0.5; Locked = $false
    Snap = $false           # dragging can also put the notch on a side or in a corner
    Edge = 'Top'            # where it is: Top, Left, Right, TopLeft, TopRight, BottomLeft or BottomRight
    Taskbar = $false        # keep it in the taskbar instead, at the left end; Edge is where it goes back to
    BarLook = 'Corner'      # in the taskbar: Corner (the dots piled up in it), Line (a row coming out of it) or Pill (a row floating beside it)
    ShowDone = $true; Sound = $true; Volume = 50; FadeIdle = $true; HideFullscreen = $true; TwoLine = $true
    ClickOpen = $false      # open the list with a click on the notch instead of by hovering
    AlertOpen = $true       # drop down to show a session that finished or needs you
    HideAfterMinutes = 5    # slide away after this long with no session activity; 0 = never
    UpdateMode = 'Notify'   # Auto = install new releases by itself, Notify = just say so, Off = never check
    LastUpdateCheck = ''
    Claude = $true          # show Claude Code sessions running in Windows
    Wsl = $true             # also show Claude Code sessions running inside WSL distros
}
# Takes over the saved settings, leaving out any value of the wrong kind, such as text for a number.
function Import-Settings($saved) {
    foreach ($k in @($settings.Keys)) {
        $value = $saved.$k
        $right = if ($settings[$k] -is [string]) { $value -is [string] }
                 elseif ($settings[$k] -is [bool]) { $value -is [bool] }
                 else { $value -is [ValueType] -and $value -isnot [bool] }
        if ($right) { $settings[$k] = $value }
    }
}
if (Test-Path -LiteralPath $settingsPath) {
    try { Import-Settings (Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json) } catch {}
}
# Written to a second file that then takes its place, so a crash or power cut can't leave half a file.
function Save-Settings {
    try {
        [IO.File]::WriteAllText("$settingsPath.tmp", ($settings | ConvertTo-Json), (New-Object Text.UTF8Encoding $true))
        Move-Item -LiteralPath "$settingsPath.tmp" $settingsPath -Force -ErrorAction Stop
    } catch { Write-ErrorLog "Settings not saved: $($_.Exception.Message)" }
}

# How much to turn the sounds up for a volume of 0 to 100: not at all at 50, 4 times at 100.
function Get-Gain($volume) { [math]::Pow([math]::Max(0.0, [math]::Min(100.0, [double]$volume)) / 50, 2) }

# Makes the sounds at the volume in the settings. Finished: three rising notes. Needs you: a two-note doorbell.
$players = @{}
function Update-Sounds {
    $gain = Get-Gain $settings.Volume
    foreach ($p in $players.Values) { $p.Stop() }   # one still playing would lose its data
    $players.done    = New-Object System.Media.SoundPlayer ([BotBar.Synth]::Chime([double[]](880, 1108.73, 1318.51), [double[]](0, 0.09, 0.18), 0.30, 1.2, 0.05 * $gain))
    $players.waiting = New-Object System.Media.SoundPlayer ([BotBar.Synth]::Chime([double[]](1318.51, 1046.50), [double[]](0, 0.24), 0.42, 1.4, 0.055 * $gain))
    foreach ($p in $players.Values) { try { $p.Load() } catch {} }
}
Update-Sounds

# Errors BotBar runs into go in BotBar.log, next to the settings. A bug report sends the end of it.
$errorLogPath = Join-Path $PSScriptRoot 'BotBar.log'
function Write-ErrorLog([string]$text) {
    try {
        # Kept small: past 256 KB only the newest part is kept
        if ((Test-Path -LiteralPath $errorLogPath) -and (Get-Item -LiteralPath $errorLogPath).Length -gt 256KB) {
            $old = [IO.File]::ReadAllText($errorLogPath)
            [IO.File]::WriteAllText($errorLogPath, $old.Substring([math]::Max(0, $old.Length - 64000)))
        }
        [IO.File]::AppendAllText($errorLogPath, "$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))  BotBar $version  $text`r`n")
    } catch {}
}

# The window is a fixed, fully transparent strip; only the pill inside it is drawn and clickable.
# The star columns either side of the pill decide where it sits and which way it grows; on a side edge
# of the screen the rows above and below it do the same. Set-Edge turns the layout for each edge.
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:bar="clr-namespace:BotBar;assembly=BOTBAR"
        Title="BotBar" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize"
        Width="520" Height="900" Top="0" FontFamily="Segoe UI" FontSize="12">
  <Grid>
    <Grid.RowDefinitions>
      <RowDefinition Name="PadTop" Height="0"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Name="PadBottom" Height="*"/>
    </Grid.RowDefinitions>
    <Grid.ColumnDefinitions>
      <ColumnDefinition Name="PadLeft" Width="*"/>
      <ColumnDefinition Width="Auto"/>
      <ColumnDefinition Name="PadRight" Width="*"/>
    </Grid.ColumnDefinitions>
    <Border Name="Slot" Grid.Row="1" Grid.Column="1" VerticalAlignment="Top">
      <bar:Skin x:Name="Pill" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Background="#F2000000" CornerRadius="0,0,24,24" Padding="18,5,18,7">
        <bar:Skin.ContextMenu>
          <ContextMenu Name="Menu"/>
        </bar:Skin.ContextMenu>
        <bar:Body x:Name="Body">
          <bar:Bend x:Name="Summary" Background="Transparent" DockPanel.Dock="Top" Orientation="Horizontal" HorizontalAlignment="Center" VerticalAlignment="Center"/>
          <StackPanel Name="Lists">
            <Border ClipToBounds="True" Width="0" Height="0" HorizontalAlignment="Left">
              <Canvas Width="0" Height="0" HorizontalAlignment="Center" VerticalAlignment="Top">
                <StackPanel Name="Alerts" Margin="4,4,4,0"/>
              </Canvas>
            </Border>
            <Border ClipToBounds="True" Width="0" Height="0" HorizontalAlignment="Left">
              <Canvas Width="0" Height="0" HorizontalAlignment="Center" VerticalAlignment="Top">
                <ScrollViewer Name="Details" Margin="4,4,4,0" Focusable="False" VerticalScrollBarVisibility="Auto">
                  <ScrollViewer.Template>
                    <ControlTemplate TargetType="ScrollViewer">
                      <Grid>
                        <ScrollContentPresenter/>
                        <ScrollBar Name="PART_VerticalScrollBar" HorizontalAlignment="Right" Width="6" MinWidth="0" Focusable="False"
                                   Maximum="{TemplateBinding ScrollableHeight}" ViewportSize="{TemplateBinding ViewportHeight}"
                                   Value="{Binding VerticalOffset, Mode=OneWay, RelativeSource={RelativeSource TemplatedParent}}"
                                   Visibility="{TemplateBinding ComputedVerticalScrollBarVisibility}">
                          <ScrollBar.Template>
                            <ControlTemplate TargetType="ScrollBar">
                              <Track Name="PART_Track" IsDirectionReversed="True">
                                <Track.Thumb>
                                  <Thumb Focusable="False" MinHeight="24">
                                    <Thumb.Template>
                                      <ControlTemplate TargetType="Thumb">
                                        <Border Background="Transparent"><Border Width="3" CornerRadius="1.5" Background="#707070" HorizontalAlignment="Right"/></Border>
                                      </ControlTemplate>
                                    </Thumb.Template>
                                  </Thumb>
                                </Track.Thumb>
                              </Track>
                            </ControlTemplate>
                          </ScrollBar.Template>
                        </ScrollBar>
                      </Grid>
                    </ControlTemplate>
                  </ScrollViewer.Template>
                  <StackPanel Name="Rows"/>
                </ScrollViewer>
              </Canvas>
            </Border>
          </StackPanel>
        </bar:Body>
      </bar:Skin>
    </Border>
  </Grid>
</Window>
'@.Replace('assembly=BOTBAR', "assembly=$([BotBar.Skin].Assembly.GetName().Name)")
$window  = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$padLeft  = $window.FindName('PadLeft')
$padRight = $window.FindName('PadRight')
$padTop    = $window.FindName('PadTop')
$padBottom = $window.FindName('PadBottom')
$lists   = $window.FindName('Lists')
$slot    = $window.FindName('Slot')
$pill    = $window.FindName('Pill')
$summary = $window.FindName('Summary')
$body    = $window.FindName('Body')
$alertsPanel = $window.FindName('Alerts')
$details = $window.FindName('Details')
$detailsBox = $details.Parent.Parent
$rows    = $window.FindName('Rows')
$menu    = $window.FindName('Menu')
$brushes = New-Object Windows.Media.BrushConverter

function Format-Span($ms) {
    $secs = [math]::Max(0, [math]::Floor($ms / 1000))
    if ($secs -lt 60) { "${secs}s" }
    elseif ($secs -lt 3600) { '{0}m' -f [math]::Floor($secs / 60) }
    else { '{0}h {1}m' -f [math]::Floor($secs / 3600), [math]::Floor(($secs % 3600) / 60) }
}

$script:files    = @{}   # session file path -> @{ Stamp; Json }: parsed again only when the file changes
$script:alive    = @{}   # "pid|procStart" -> @{ Alive; At }: each process is checked every $aliveSeconds
$script:wslFiles = @()   # @{ Distro; Json } for live WSL sessions, from the last WSL poll
$script:wslText  = @{}   # "distro/file" -> @{ Text; Json }, so unchanged WSL files aren't parsed again
$script:wslJob   = $null
$script:wslNext  = [datetime]::MinValue
$script:wslError = $null

# A session file's contents, parsed only when its size or write time has changed. A file caught
# half-written keeps its last good contents instead of dropping the session for a tick.
function Read-SessionFile($f) {
    $stamp = "$($f.LastWriteTimeUtc.Ticks)|$($f.Length)"
    $cached = $script:files[$f.FullName]
    if ($cached -and $cached.Stamp -eq $stamp) { return $cached.Json }
    try { $j = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json }
    catch { if ($cached) { return $cached.Json } else { return $null } }
    $script:files[$f.FullName] = @{ Stamp = $stamp; Json = $j }
    $j
}

# Whether the process that owns a session file is still running. Looked up at most every
# $aliveSeconds per process, so a closed session can linger that long before it disappears.
function Test-SessionAlive($j, $key) {
    $now = [datetime]::UtcNow   # local time jumps an hour twice a year
    $cached = $script:alive[$key]
    if ($cached -and ($now - $cached.At).TotalSeconds -lt $aliveSeconds) { return $cached.Alive }
    $ok = $false
    $id = $j.pid -as [int]
    $proc = if ($id -gt 0) { Get-Process -Id $id -ErrorAction SilentlyContinue }
    if ($proc) {
        $ok = $true
        # A crashed session can leave its file behind, and Windows may hand its PID to another
        # program later. procStart is the process start time (UTC FILETIME), so a mismatch means
        # the PID now belongs to someone else. If the start time can't be read (an elevated
        # process), trust the PID.
        if ($j.procStart) {
            $started = try { $proc.StartTime.ToFileTimeUtc() } catch { $null }
            if ($null -ne $started -and "$started" -ne "$($j.procStart)") { $ok = $false }
        }
    }
    $script:alive[$key] = @{ Alive = $ok; At = $now }
    $ok
}

# A value from a status file as one line of text of a sensible length.
function Get-Line($value) {
    $t = ("$value" -replace '[\s\x00-\x1F]+', ' ').Trim()
    $t.Substring(0, [math]::Min(260, $t.Length))
}

# A status file from ~/.botbar/sessions, checked and tidied into the fields BotBar uses, or nothing if
# it can't be shown. Anyone's hook can write these, so a wrong value must never break the notch.
function ConvertFrom-AgentStatus($j, $file, $now) {
    $procId = 0
    if (-not [int]::TryParse("$($j.pid)", [ref]$procId) -or $procId -le 0) { return }
    $text = @{}
    foreach ($k in 'tool', 'sessionId', 'status', 'waitingFor', 'name', 'cwd', 'procStart') {
        $t = Get-Line $j.$k
        $text[$k] = if ($t) { $t } else { $null }
    }
    if (-not $text.tool) { return }
    # Without a usable time (missing, not milliseconds, or in the future) the file's own is used.
    $changed = [long]0
    if (-not [long]::TryParse("$($j.statusUpdatedAt)", [ref]$changed) -or $changed -lt 100000000000 -or $changed -gt $now + 60000) {
        $changed = ([DateTimeOffset]$file.LastWriteTimeUtc).ToUnixTimeMilliseconds()
    }
    [pscustomobject]@{
        tool = $text.tool; sessionId = $(if ($text.sessionId) { $text.sessionId } else { $file.BaseName })
        pid = $procId; procStart = $text.procStart; cwd = $text.cwd; name = $text.name
        status = $text.status; waitingFor = $text.waitingFor; statusUpdatedAt = $changed
    }
}

# One session from its status file. $distro is set for sessions running inside WSL.
function ConvertTo-Session($j, $now, $distro) {
    # Claude Code writes busy / shell while working, waiting (with a waitingFor reason)
    # when it is blocked on the user, and idle once the turn is over. CodexHook.ps1 uses the same words.
    $state = switch ("$($j.status)") {
        'busy'    { 'busy' }
        'shell'   { 'busy' }
        'waiting' { 'waiting' }
        default   { 'done' }
    }

    # Without a usable time, or with one in the future, it counts as just changed.
    $since = $j.statusUpdatedAt -as [long]
    if (-not $since) { $since = $j.startedAt -as [long] }
    if (-not $since -or $since -lt 0 -or $since -gt $now) { $since = $now }
    $mins  = [math]::Max(0, [math]::Floor(($now - $since) / 60000))
    $age   = if ($mins -lt 1) { 'now' } elseif ($mins -lt 60) { "${mins}m" }
             elseif ($mins -lt 1440) { '{0}h' -f [math]::Floor($mins / 60) }
             else { '{0}d' -f [math]::Floor($mins / 1440) }

    # Split on either slash: WSL sessions have Linux paths.
    $folder = if ($j.cwd) { Get-Line @("$($j.cwd)".TrimEnd('\', '/') -split '[\\/]')[-1] } else { '' }
    # With its process: the same session can be open in two terminals, each with a state of its own.
    $id = "$($j.tool)$($j.sessionId):$($j.pid)"
    [pscustomobject]@{
        Id     = if ($distro) { "wsl:${distro}:$id" } else { $id }
        Tool   = if ($j.tool -eq 'codex') { 'Codex' } elseif ($distro) { "Claude Code in WSL ($distro)" }
                 elseif ($j.tool) { "$($j.tool)" } else { 'Claude Code' }
        State  = $state
        Reason = Get-Line $j.waitingFor
        Name   = if ($j.name) { Get-Line $j.name } else { $folder }
        Folder = $folder
        Age    = $age
        Since  = $since
        Unseen = $false    # finished since you last looked at it
        Took   = $null     # how long the turn that just finished ran
        # Desktop-app sessions can be opened with a deep link; terminal sessions cannot.
        Url    = if ($j.hostSessionId -match '^local_[A-Za-z0-9-]+\z') { "claude://claude.ai/epitaxy/$($j.hostSessionId)" } else { $null }
        Pid    = $j.pid -as [int]
        Distro = $distro   # the WSL distro it runs in; its Pid is then a Linux one
    }
}

function Get-Sessions {
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $seenFiles = @{}; $seenProcs = @{}
    foreach ($dir in $sessionDir, $codexSessionDir, $agentSessionDir) {
        if ($dir -eq $sessionDir -and -not $settings.Claude) { continue }
        foreach ($f in Get-ChildItem -LiteralPath $dir -Filter *.json -ErrorAction SilentlyContinue) {
            $seenFiles[$f.FullName] = $true
            $j = Read-SessionFile $f
            if ($j -and $dir -eq $agentSessionDir) { $j = ConvertFrom-AgentStatus $j $f $now }
            if (-not $j -or -not $j.pid) { continue }
            $key = "$($j.pid)|$($j.procStart)"
            $seenProcs[$key] = $true
            if (-not (Test-SessionAlive $j $key)) { continue }
            ConvertTo-Session $j $now
        }
    }
    # Forget files that have been deleted and processes no file mentions any more.
    foreach ($k in @($script:files.Keys)) { if (-not $seenFiles[$k]) { $script:files.Remove($k) } }
    foreach ($k in @($script:alive.Keys)) { if (-not $seenProcs[$k]) { $script:alive.Remove($k) } }

    if ($settings.Wsl) { foreach ($w in $script:wslFiles) { ConvertTo-Session $w.Json $now $w.Distro } }
}

# --- WSL: Claude Code inside a distro keeps its status files in the distro's own ~/.claude/sessions ---
# Only distros that are already running are looked at: opening \\wsl$ paths or running a command in
# a stopped distro would start it. Everything runs on a background runspace through wsl.exe, one
# call per running distro every $wslSeconds, and that call also reports which sessions are still alive.

# Distros that have been set up for this user, read from the registry so that machines without WSL
# never run wsl.exe at all (Windows 11 ships a wsl.exe that only offers to install it).
function Test-WslInstalled {
    if (-not $wslExe) { return $false }
    [bool](Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction SilentlyContinue)
}

$wslPoll = {
    param($exe, $dirOverride)
    $ErrorActionPreference = 'Stop'
    function Invoke-Wsl($arguments) {
        $si = New-Object Diagnostics.ProcessStartInfo $exe, $arguments
        $si.UseShellExecute = $false
        $si.CreateNoWindow = $true
        $si.RedirectStandardOutput = $true
        $si.RedirectStandardError = $true
        $si.EnvironmentVariables['WSL_UTF8'] = '1'   # newer wsl.exe; older ones answer in UTF-16 regardless
        $p = [Diagnostics.Process]::Start($si)
        try {
            $buffer = New-Object IO.MemoryStream
            $copy = $p.StandardOutput.BaseStream.CopyToAsync($buffer)
            [void]$p.StandardError.ReadToEndAsync()
            if (-not $p.WaitForExit(8000)) { try { $p.Kill() } catch {}; throw "wsl.exe $arguments took too long" }
            [void]$copy.Wait(2000)
            $bytes = $buffer.ToArray()
            $text = if ([Array]::IndexOf($bytes, [byte]0) -ge 0) { [Text.Encoding]::Unicode.GetString($bytes) } else { [Text.Encoding]::UTF8.GetString($bytes) }
            @{ Code = $p.ExitCode; Text = $text.TrimStart([char]0xFEFF) }
        } finally { $p.Dispose() }
    }

    # Prints each session file whose process is alive and is Claude Code: a marker line with the file
    # name, then the JSON on one line. The cmdline check catches a leftover file whose PID was reused.
    $dir = if ($dirOverride) { "'" + ($dirOverride -replace "'", "'\''") + "'" } else { '"$HOME/.claude/sessions"' }
    $sh = @"
d=$dir
[ -d "`$d" ] || exit 0
for f in "`$d"/*.json; do
  [ -f "`$f" ] || continue
  pid=`$(sed -n 's/.*"pid"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' "`$f" | head -n 1)
  [ -n "`$pid" ] && [ -r "/proc/`$pid/cmdline" ] || continue
  tr '\000' ' ' < "/proc/`$pid/cmdline" | grep -q claude || continue
  printf '@@BOTBAR %s\n' "`${f##*/}"
  tr -d '\r\n' < "`$f"; echo
done
"@ -replace "`r", ''
    # Sent as base64 so no quoting or stdin encoding (Windows PowerShell adds a byte-order mark) gets in the way.
    $encoded = [Convert]::ToBase64String([Text.UTF8Encoding]::new($false).GetBytes($sh))

    $list = Invoke-Wsl '--list --running --quiet'
    # "No running distributions" is reported with a non-zero exit code.
    $distros = if ($list.Code -eq 0) {
        @($list.Text -split "`r?`n" | ForEach-Object { $_.Trim() } |
          Where-Object { $_ -and $_ -notmatch '^(docker-desktop|rancher-desktop)' })
    } else { @() }

    $records = New-Object Collections.ArrayList
    $failed = New-Object Collections.ArrayList
    foreach ($d in $distros) {
        try {
            # wsl.exe reads its own command line and keeps quotes around a distro name, so the name
            # goes unquoted; WSL only allows letters, digits, '.', '-' and '_' in one anyway.
            if ($d -notmatch '^[A-Za-z0-9._-]+$') { continue }
            $r = Invoke-Wsl "-d $d -e sh -c `"echo $encoded | base64 -d | sh`""
            if ($r.Code -ne 0) { throw "wsl.exe exited with code $($r.Code): $("$($r.Text)".Trim())" }
            $lines = $r.Text -split "`n"
            for ($i = 0; $i -lt $lines.Count - 1; $i++) {
                if ($lines[$i] -like '@@BOTBAR *') {
                    [void]$records.Add(@{ Distro = $d; File = $lines[$i].Substring(9).Trim(); Text = $lines[$i + 1].Trim() })
                    $i++
                }
            }
        } catch { [void]$failed.Add(@{ Distro = $d; Error = $_.Exception.Message }) }
    }
    @{ Records = @($records); Failed = @($failed) }
}

function Start-WslPoll {
    if ($script:wslJob -or -not $settings.Wsl -or [datetime]::UtcNow -lt $script:wslNext) { return }
    if (-not (Test-WslInstalled)) { $script:wslFiles = @(); $script:wslNext = [datetime]::UtcNow.AddMinutes(1); return }
    $ps = [powershell]::Create()
    [void]$ps.AddScript($wslPoll).AddArgument($wslExe).AddArgument($env:BOTBAR_WSL_SESSIONS)
    $script:wslJob = @{ Ps = $ps; Handle = $ps.BeginInvoke() }
}

function Receive-WslPoll {
    $j = $script:wslJob
    if (-not $j -or -not $j.Handle.IsCompleted) { return }
    $script:wslJob = $null
    $script:wslNext = [datetime]::UtcNow.AddSeconds($wslSeconds)
    $result = $null
    try { $result = @($j.Ps.EndInvoke($j.Handle))[0] }
    catch {
        $why = if ($_.Exception.InnerException) { $_.Exception.InnerException.Message } else { $_.Exception.Message }
        # Logged once, not every few seconds while it keeps failing.
        if ($why -ne $script:wslError) { Write-ErrorLog "WSL check failed: $why" }
        $script:wslError = $why
        return
    } finally { $j.Ps.Dispose() }
    if (-not $settings.Wsl) { $script:wslFiles = @(); return }

    $problems = @($result.Failed | ForEach-Object { "$($_.Distro): $($_.Error)" }) -join '; '
    if ($problems -and $problems -ne $script:wslError) { Write-ErrorLog "WSL check failed for $problems" }
    $script:wslError = $problems

    # A distro that didn't answer this time keeps the sessions it had.
    $failedDistros = @($result.Failed | ForEach-Object { $_.Distro })
    $files = @($script:wslFiles | Where-Object { $failedDistros -contains $_.Distro })
    $seen = @{}
    foreach ($r in $result.Records) {
        $key = "$($r.Distro)/$($r.File)"
        $seen[$key] = $true
        $cached = $script:wslText[$key]
        if ($cached -and $cached.Text -eq $r.Text) { $json = $cached.Json }
        else {
            $json = try { $r.Text | ConvertFrom-Json } catch { if ($cached) { $cached.Json } }
            if (-not $json) { continue }
            $script:wslText[$key] = @{ Text = $r.Text; Json = $json }
        }
        if ($json.pid) { $files += @{ Distro = $r.Distro; Json = $json } }
    }
    foreach ($k in @($script:wslText.Keys)) {
        if (-not $seen[$k] -and $failedDistros -notcontains ($k -split '/', 2)[0]) { $script:wslText.Remove($k) }
    }
    $script:wslFiles = $files
}

# Colour for a session: finished-and-already-seen sessions are dimmed.
function Get-Tone($s) { if ($s.State -eq 'done' -and -not $s.Unseen) { 'seen' } else { $s.State } }

function Get-Status($s) {
    switch ($s.State) {
        'busy'    { "In progress $([char]0xB7) $($s.Age)" }
        'waiting' {
            $why = if ($s.Reason) { $s.Reason.Substring(0, 1).ToUpper() + $s.Reason.Substring(1) } else { 'Waiting for you' }
            "$why $([char]0xB7) $($s.Age)"
        }
        default   { "$(if ($s.Unseen) { 'Finished' } else { 'Done' }) $([char]0xB7) $($s.Age)" }
    }
}

function Get-AlertStatus($s) {
    if ($s.State -eq 'waiting') { 'Needs you' + $(if ($s.Reason) { " $([char]0xB7) $($s.Reason)" }) }
    else { 'Finished' + $(if ($s.Took) { " in $($s.Took)" }) }
}

function New-Dot($tone) {
    $dot = New-Object Windows.Shapes.Ellipse
    $dot.Width = 8; $dot.Height = 8
    $dot.VerticalAlignment = 'Center'
    $dot.Fill = $brushes.ConvertFromString($(if ($colors[$tone]) { $colors[$tone] } else { '#555555' }))
    if ($tone -eq 'seen') { $dot.Fill = $brushes.ConvertFromString($colors.done); $dot.Opacity = 0.35 }
    if ($tone -in 'waiting', 'busy') {
        $pulse = New-Object Windows.Media.Animation.DoubleAnimation(1.0, 0.25, [TimeSpan]::FromMilliseconds(700))
        $pulse.AutoReverse = $true
        $pulse.RepeatBehavior = [Windows.Media.Animation.RepeatBehavior]::Forever
        $dot.BeginAnimation([Windows.UIElement]::OpacityProperty, $pulse)
    }
    $dot
}

function New-Text($text, $color, $margin) {
    $t = New-Object Windows.Controls.TextBlock
    $t.Text = $text
    $t.Foreground = $brushes.ConvertFromString($color)
    $t.Margin = $margin
    $t.VerticalAlignment = 'Center'
    $t
}

# One session entry. Two-line: name, then project and status underneath. One-line: all in a row.
# Clicking it marks the session as seen and opens it in the Claude desktop app.
function New-Row($s, $status) {
    $tone = Get-Tone $s
    $dot  = New-Dot $tone
    $name = New-Text $s.Name $(if ($tone -eq 'seen') { '#B8B8B8' } else { '#FFFFFF' }) '0'
    $name.TextTrimming = 'CharacterEllipsis'
    $row = New-Object Windows.Controls.DockPanel
    [Windows.Controls.DockPanel]::SetDock($dot, 'Left')

    if ($settings.TwoLine) {
        $row.MaxWidth = 340   # as wide as the longest row needs, up to this
        $dot.VerticalAlignment = 'Top'
        $dot.Margin = '0,5,0,0'
        [void]$row.Children.Add($dot)

        $sub = New-Object Windows.Controls.TextBlock
        $sub.FontSize = 11
        $sub.Margin = '0,1,0,0'
        $sub.TextTrimming = 'CharacterEllipsis'
        $project = New-Object Windows.Documents.Run "$($s.Folder)  $([char]0xB7)  "
        $project.Foreground = $brushes.ConvertFromString('#8A8A8A')
        $state = New-Object Windows.Documents.Run $status
        $state.Foreground = $brushes.ConvertFromString($colors[$tone])
        [void]$sub.Inlines.Add($project)
        [void]$sub.Inlines.Add($state)

        $text = New-Object Windows.Controls.StackPanel
        $text.Margin = '10,0,0,0'
        [void]$text.Children.Add($name)
        [void]$text.Children.Add($sub)
        [void]$row.Children.Add($text)
    } else {
        $row.MaxWidth = 420
        $right = New-Text $status $colors[$tone] '12,0,0,0'
        [Windows.Controls.DockPanel]::SetDock($right, 'Right')
        [void]$row.Children.Add($right)
        [void]$row.Children.Add($dot)
        $project = New-Text $s.Folder '#8A8A8A' '10,0,0,0'
        $project.MaxWidth = 120
        $project.TextTrimming = 'CharacterEllipsis'
        [Windows.Controls.DockPanel]::SetDock($project, 'Right')
        [void]$row.Children.Add($project)
        $name.Margin = '8,0,0,0'
        [void]$row.Children.Add($name)
    }

    $item = New-Object Windows.Controls.Border
    $item.Child = $row
    $item.Padding = '8,3,8,3'
    $item.CornerRadius = 10
    $item.Background = [Windows.Media.Brushes]::Transparent
    $item.Tag = $s
    $item.Cursor = [Windows.Input.Cursors]::Hand
    $item.Add_MouseEnter({ $this.Background = $brushes.ConvertFromString('#2A2A2A') })
    $item.Add_MouseLeave({ $this.Background = [Windows.Media.Brushes]::Transparent })
    $item.Add_MouseLeftButtonUp({
        $seen = $script:info[$this.Tag.Id]
        if ($seen) { $seen.Unseen = $false }
        $script:lastSignature = $null
        if ($this.Tag.Url) { Start-Process $this.Tag.Url }
        elseif ($this.Tag.Distro) { Start-TabFocus (Show-WslTerminal $this.Tag.Distro) }
        else { [void](Show-Terminal $this.Tag.Pid); Start-TabFocus $this.Tag.Pid }
    })
    $item
}

# --- Codex support: BotBar's handlers in ~/.codex/hooks.json, next to any hooks you already have ---
$codexEvents = 'UserPromptSubmit', 'PermissionRequest', 'PostToolUse', 'Stop', 'Interrupt', 'SessionEnd'

function Test-OurHandler($h) { "$($h.command)" -like '*botbar\codex-hook.ps1*' }

function Read-CodexHooks {
    if (-not (Test-Path -LiteralPath $codexHooksFile)) { return [pscustomobject]@{ hooks = [pscustomobject]@{} } }
    $cfg = Get-Content -LiteralPath $codexHooksFile -Raw -Encoding UTF8 | ConvertFrom-Json   # throws on a broken file: leave it alone
    if (-not $cfg) { $cfg = [pscustomobject]@{} }
    if (-not $cfg.hooks) { $cfg | Add-Member -Force hooks ([pscustomobject]@{}) }
    $cfg
}

function Test-CodexHooks {
    try {
        $cfg = Read-CodexHooks
        foreach ($e in $codexEvents) { if (-not @($cfg.hooks.$e | ForEach-Object { $_.hooks } | Where-Object { Test-OurHandler $_ })) { return $false } }
        (Test-Path -LiteralPath $codexHookScript)
    } catch { $false }
}

# Strips BotBar's handlers from every event, dropping groups and events left empty.
function Remove-OurHandlers($cfg) {
    foreach ($e in @($cfg.hooks.PSObject.Properties | ForEach-Object { $_.Name })) {
        $groups = @(foreach ($g in @($cfg.hooks.$e)) {
            $keep = @($g.hooks | Where-Object { -not (Test-OurHandler $_) })
            if ($keep.Count) { $g.hooks = $keep; $g }
        })
        if ($groups.Count) { $cfg.hooks.$e = $groups } else { $cfg.hooks.PSObject.Properties.Remove($e) }
    }
}

function Save-CodexHooks($cfg) {
    New-Item -ItemType Directory -Force $codexHome | Out-Null
    $backup = "$codexHooksFile.botbar-backup"
    if ((Test-Path -LiteralPath $codexHooksFile) -and -not (Test-Path -LiteralPath $backup)) { Copy-Item -LiteralPath $codexHooksFile $backup }
    [IO.File]::WriteAllText($codexHooksFile, ($cfg | ConvertTo-Json -Depth 20), (New-Object Text.UTF8Encoding $false))
}

# Copies the hook script to a fixed place under ~/.codex, so hooks.json keeps working wherever
# BotBar itself runs from. Only rewrites it when it changed.
function Copy-CodexHookScript {
    $src = Join-Path $PSScriptRoot 'CodexHook.ps1'
    if (-not (Test-Path -LiteralPath $src)) { return }
    $new = [IO.File]::ReadAllText($src)
    if ((Test-Path -LiteralPath $codexHookScript) -and [IO.File]::ReadAllText($codexHookScript) -eq $new) { return }
    New-Item -ItemType Directory -Force (Split-Path $codexHookScript) | Out-Null
    [IO.File]::WriteAllText($codexHookScript, $new, (New-Object Text.UTF8Encoding $true))
}

# Codex runs hooks through cmd in the project's folder, where cmd looks for programs first. So
# PowerShell goes by its full path: a project could otherwise bring a powershell.exe of its own.
# Versions up to 1.1.1 left the path out.
function Test-CodexHooksUnsafe {
    try {
        $ours = @((Read-CodexHooks).hooks.PSObject.Properties | ForEach-Object { $_.Value } | ForEach-Object { $_.hooks } | Where-Object { Test-OurHandler $_ })
        [bool]@($ours | Where-Object { $_.command -like 'powershell*' })
    } catch { $false }
}

function Install-CodexHooks {
    Copy-CodexHookScript
    $cfg = Read-CodexHooks
    Remove-OurHandlers $cfg
    $command = '{0}\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{1}"' -f $env:windir, $codexHookScript
    foreach ($e in $codexEvents) {
        $handler = [ordered]@{ type = 'command'; command = $command; timeout = $(if ($e -in 'SessionEnd', 'Interrupt') { 3 } else { 10 }) }
        # After an approval the session goes back to busy; that runs in the background so tool calls aren't slowed.
        if ($e -eq 'PostToolUse') { $handler.async = $true }
        $group = [pscustomobject]@{ hooks = @([pscustomobject]$handler) }
        $cfg.hooks | Add-Member -Force $e (@(@($cfg.hooks.$e) | Where-Object { $_ }) + $group)
    }
    Save-CodexHooks $cfg
}

function Uninstall-CodexHooks {
    $cfg = Read-CodexHooks
    Remove-OurHandlers $cfg
    Save-CodexHooks $cfg
    Remove-Item -LiteralPath $codexSessionDir -Recurse -Force -ErrorAction SilentlyContinue
}

# BotBar's uninstaller runs "BotBar.ps1 -Uninstall": take BotBar's hooks back out of Codex and stop.
if ($args -contains '-Uninstall') {
    try {
        $cfg = Read-CodexHooks
        $ours = @($cfg.hooks.PSObject.Properties | ForEach-Object { $_.Value } | ForEach-Object { $_.hooks } | Where-Object { Test-OurHandler $_ })
        if ($ours) { Uninstall-CodexHooks }
    } catch {}
    Remove-Item -LiteralPath (Split-Path $codexHookScript) -Recurse -Force -ErrorAction SilentlyContinue
    $mutex.ReleaseMutex()
    exit
}

# Keep the installed copy of the hook script current when a newer BotBar runs.
$codexTrust = 'Codex asks you to trust new hooks before they run: open Codex and run /hooks (or Settings > Hooks in the app) and trust the BotBar ones. Sessions then show up once you send a prompt.'
$script:hooksReplaced = $false
if (Test-CodexHooks) {
    try {
        Copy-CodexHookScript
        if (Test-CodexHooksUnsafe) { Install-CodexHooks; $script:hooksReplaced = $true }
    } catch { Write-ErrorLog "Codex hooks not updated: $($_.Exception.Message)" }
}

# --- Updates: compares against the latest GitHub release and can install it ---
# BOTBAR_RELEASE_API points the checker somewhere else, for testing with a fake release.
$releaseApi  = if ($env:BOTBAR_RELEASE_API) { $env:BOTBAR_RELEASE_API } else { 'https://api.github.com/repos/Nvnx/Botbar/releases/latest' }
$releasePage = 'https://github.com/Nvnx/Botbar/releases/latest'
$installDir  = Join-Path $env:LOCALAPPDATA 'Programs\BotBar'
# BotBar-Portable.exe says where it is. Clear it so programs BotBar opens don't inherit it.
$portableExe = $env:BOTBAR_PORTABLE_EXE
$env:BOTBAR_PORTABLE_EXE = $null
$portable    = [bool]($portableExe -and (Test-Path -LiteralPath $portableExe) -and $PSScriptRoot -eq (Join-Path (Split-Path -LiteralPath $portableExe) 'BotBar-data'))
# What updates this copy: the portable exe replaces itself, and a copy BotBar-Setup.exe installed
# (it leaves its uninstaller there) runs the new setup. A git clone or unzipped folder has
# neither, so you update it yourself.
$setupInstall = (-not $portable) -and $PSScriptRoot -eq $installDir -and (Test-Path (Join-Path $installDir 'unins000.exe'))
$selfExe     = if ($portable) { $portableExe } else { $null }
$exeInstall  = $portable -or $setupInstall
$assetName   = if ($portable) { 'BotBar-Portable.exe' } else { 'BotBar-Setup.exe' }
$updateTemp  = Join-Path ([IO.Path]::GetTempPath()) 'BotBar-update'   # where a downloaded setup waits
$script:update     = $null    # @{ Version; Url; Digest; Page } once a newer release is known
$script:job        = $null    # the check or download running in the background
$script:installing = $false
$script:download   = $null    # the file being downloaded
$script:restartWith = $null   # the new exe (or the setup) to start once this copy has exited
$script:restartArgs = @()

# A setup from an earlier update has finished by the time the new version runs.
if ($setupInstall) { Remove-Item $updateTemp -Recurse -Force -ErrorAction SilentlyContinue }

function Test-Newer($tag) { try { [version]("$tag" -replace '^v') -gt [version]$version } catch { $false } }

function Show-Message($text, $icon = 'Information') { [void][Windows.MessageBox]::Show($text, 'BotBar', 'OK', $icon) }

# Web requests run on a background runspace so the notch never freezes; the 1-second timer
# collects the result through Receive-Job.
function Start-Background($kind, $asked, [scriptblock]$work, $arguments) {
    $ps = [powershell]::Create()
    [void]$ps.AddScript($work)
    foreach ($a in $arguments) { [void]$ps.AddArgument($a) }
    $script:job = @{ Kind = $kind; Asked = $asked; Ps = $ps; Handle = $ps.BeginInvoke() }
}

function Start-UpdateCheck([switch]$Asked) {
    if ($script:job) { if ($Asked) { Show-Message 'BotBar is already checking for updates.' }; return }
    Start-Background 'check' ([bool]$Asked) {
        param($api, $agent)
        $ErrorActionPreference = 'Stop'
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        try { Invoke-RestMethod $api -UseBasicParsing -TimeoutSec 20 -Headers @{ 'User-Agent' = $agent; Accept = 'application/vnd.github+json' } }
        catch {
            # 404 = nothing published yet, which just means there's nothing newer.
            if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 404) { [pscustomobject]@{ assets = @() } } else { throw }
        }
    } @($releaseApi, "BotBar/$version")
}

function Install-Update {
    $u = $script:update
    if (-not $u -or $script:installing -or $script:job) { return }
    # Without a published checksum the download can't be checked, so only offer the page.
    if (-not $exeInstall -or $u.Digest -notmatch '^sha256:[0-9a-fA-F]{64}$') { Start-Process $u.Page; return }
    $script:installing = $true
    $script:lastSignature = $null
    if ($portable) { $script:download = "$selfExe.download" }
    else {
        Remove-Item $updateTemp -Recurse -Force -ErrorAction SilentlyContinue
        New-Item -ItemType Directory -Force $updateTemp | Out-Null
        $script:download = Join-Path $updateTemp 'BotBar-Setup.exe'
    }
    Start-Background 'download' $false {
        param($url, $out, $agent)
        $ErrorActionPreference = 'Stop'
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        # Not Invoke-WebRequest, which can't save to a folder with [ or ] in its name
        $web = New-Object Net.WebClient
        $web.Headers['User-Agent'] = $agent
        try { $web.DownloadFile($url, $out) } finally { $web.Dispose() }
    } @($u.Url, $script:download, "BotBar/$version")
}

function Receive-Background {
    $j = $script:job
    if (-not $j -or -not $j.Handle.IsCompleted) { return }
    $script:job = $null
    $result = $null; $failure = $null
    try { $result = @($j.Ps.EndInvoke($j.Handle))[0] }
    catch { $failure = if ($_.Exception.InnerException) { $_.Exception.InnerException.Message } else { $_.Exception.Message } }
    finally { $j.Ps.Dispose() }
    $script:lastSignature = $null
    if ($j.Kind -eq 'check') { Complete-Check $result $failure $j.Asked } else { Complete-Download $failure }
}

function Complete-Check($r, $failure, $asked) {
    $now = Get-Date
    if ($failure) {
        # Offline or GitHub unreachable: try again in an hour rather than tomorrow.
        $settings.LastUpdateCheck = $now.AddHours(-23).ToString('o'); Save-Settings
        Write-ErrorLog "Update check failed: $failure"
        if ($asked) { Show-Message "Couldn't check for updates.`n`n$failure" 'Warning' }
        return
    }
    $settings.LastUpdateCheck = $now.ToString('o'); Save-Settings
    # Only a release carrying this kind of exe (installed or portable), from this repo's own downloads, counts.
    $asset = @($r.assets | Where-Object { $_.name -eq $assetName -and "$($_.browser_download_url)" -like 'https://github.com/Nvnx/Botbar/releases/download/*' })[0]
    if ($r -and (Test-Newer $r.tag_name) -and $asset) {
        $script:update = @{
            Version = "$($r.tag_name)" -replace '^v'
            Url     = $asset.browser_download_url
            Digest  = "$($asset.digest)"
            Page    = if ("$($r.html_url)" -like 'https://github.com/Nvnx/Botbar/releases/*') { $r.html_url } else { $releasePage }
        }
        if ($asked) {
            $what = if ($exeInstall) { 'Install it now? BotBar restarts by itself.' } else { 'Open the download page?' }
            $answer = [Windows.MessageBox]::Show("BotBar $($script:update.Version) is available (you have $version).`n`n$what", 'BotBar', 'YesNo', 'Information')
            if ($answer -eq 'Yes') { Install-Update }
        }
    } else {
        $script:update = $null
        if ($asked) { Show-Message "BotBar is up to date (version $version)." }
    }
}

function Complete-Download($failure) {
    $file = $script:download
    $problem = $failure
    if (-not $problem) {
        # Must be a Windows program, and match the checksum GitHub publishes for the file.
        $head = [byte[]]::new(2)
        try { $fs = [IO.File]::OpenRead($file); [void]$fs.Read($head, 0, 2); $fs.Close() } catch {}
        if ([Text.Encoding]::ASCII.GetString($head) -ne 'MZ') { $problem = "the download isn't a program" }
        elseif ($script:update.Digest -notmatch '^sha256:([0-9a-fA-F]{64})$') {
            $problem = "the release has no published checksum to check it against"
        }
        elseif ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $Matches[1].ToUpper()) {
            $problem = "the download doesn't match its published checksum"
        }
    }
    if ($problem) {
        Remove-Item -LiteralPath $file -ErrorAction SilentlyContinue
        $script:installing = $false
        $script:update.Failed = $true     # don't keep retrying an automatic install of a bad release
        Write-ErrorLog "Update to $($script:update.Version) failed: $problem"
        Show-Message "BotBar couldn't install the update: $problem.`n`nYou can download it from $releasePage" 'Warning'
        return
    }
    if ($setupInstall) {
        # The setup installs over this copy once it has quit, then starts the new version.
        $script:restartWith = $file
        $script:restartArgs = '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART'
        $window.Close()
        return
    }
    try { Move-Item -Force -LiteralPath $file $selfExe -ErrorAction Stop }
    catch {
        Remove-Item -LiteralPath $file -ErrorAction SilentlyContinue
        $script:installing = $false
        $script:update.Failed = $true
        Write-ErrorLog "Update to $($script:update.Version) couldn't replace the exe: $($_.Exception.Message)"
        Show-Message "BotBar couldn't replace $selfExe.`n`n$($_.Exception.Message)" 'Warning'
        return
    }
    # The new exe unpacks the new scripts and starts them once this copy has let go of the single-instance lock.
    $script:restartWith = $selfExe
    $window.Close()
}

# Called every second: runs the daily check and, in Auto mode, installs once nothing is running.
function Update-Updates {
    Receive-Background
    if ($settings.UpdateMode -eq 'Off') { return }
    $last = try { [datetime]::Parse($settings.LastUpdateCheck) } catch { [datetime]::MinValue }
    $hours = ((Get-Date) - $last).TotalHours
    if (-not $script:job -and ($hours -ge 24 -or $hours -lt 0)) { Start-UpdateCheck }   # below 0: the clock was wrong before
    if ($settings.UpdateMode -eq 'Auto' -and $exeInstall -and $script:update -and -not $script:update.Failed -and
        $script:update.Digest -match '^sha256:[0-9a-fA-F]{64}$' -and
        $script:active -eq 0 -and -not $script:alerts -and -not $menu.IsOpen) { Install-Update }
}

# The line at the foot of the open list when a new version is out. Clicking it installs.
function New-UpdateRow {
    $label = if ($script:installing) { "Updating to BotBar $($script:update.Version)$([char]0x2026)" }
             elseif ($exeInstall) { "BotBar $($script:update.Version) is available $([char]0xB7) click to update" }
             else { "BotBar $($script:update.Version) is available $([char]0xB7) click to download" }
    $item = New-Object Windows.Controls.Border
    $item.Child = New-Text $label $colors.busy '0'
    $item.Padding = '8,3,8,3'
    $item.Margin = '0,2,0,0'
    $item.CornerRadius = 10
    $item.Background = [Windows.Media.Brushes]::Transparent
    $item.Cursor = [Windows.Input.Cursors]::Hand
    $item.Add_MouseEnter({ $this.Background = $brushes.ConvertFromString('#2A2A2A') })
    $item.Add_MouseLeave({ $this.Background = [Windows.Media.Brushes]::Transparent })
    $item.Add_MouseLeftButtonUp({ Install-Update })
    $item
}

# Brings a CLI session's terminal to the front: walks up from the claude process to the first
# ancestor that owns a window (Windows Terminal, the console host, VS Code, ...). Picking the
# right Windows Terminal tab is Start-TabFocus's job.
function Show-Terminal($procId, $procs) {
    if (-not $procs) { $procs = Get-ProcessTable }
    $id = $procId
    for ($hop = 0; $hop -lt 8 -and $id -and $procs[$id]; $hop++) {
        $hwnd = try { (Get-Process -Id $id -ErrorAction Stop).MainWindowHandle } catch { [IntPtr]::Zero }
        if ($hwnd -ne [IntPtr]::Zero) {
            if ([BotBar.Native]::IsIconic($hwnd)) { [void][BotBar.Native]::ShowWindow($hwnd, 9) }   # SW_RESTORE
            [void][BotBar.Native]::SetForegroundWindow($hwnd)
            return $true
        }
        $id = [int]$procs[$id].ParentProcessId
    }
    $false
}

# --- Windows Terminal tabs ---
# Run in a separate, hidden PowerShell: it detaches from its own console and attaches to the
# session's, which BotBar can't do to itself without losing its own console. It reads the console's
# title (what Windows Terminal shows on the tab) and selects the one tab with that title through
# UI Automation. If no tab or several tabs carry it, the console gets a unique title for a moment
# so the tab can be told apart, and the old title goes back unless the program has set a newer one.
# Exit codes: 0 tab selected, 2 Windows Terminal not running, 3 can't attach to the session's
# console, 4 no matching tab (a classic console window, VS Code, a renamed tab, ...), 5 error.
$tabHelper = @'
param([int]$TargetPid)
$ErrorActionPreference = 'Stop'
try {
    if (-not (Get-Process WindowsTerminal -ErrorAction SilentlyContinue)) { exit 2 }
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
    Add-Type -Namespace BotBarTab -Name Native -MemberDefinition @"
[DllImport("kernel32.dll")] public static extern bool FreeConsole();
[DllImport("kernel32.dll")] public static extern bool AttachConsole(uint pid);
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern int GetConsoleTitleW(System.Text.StringBuilder title, int size);
[DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern bool SetConsoleTitleW(string title);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr hWnd, System.Text.StringBuilder name, int max);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int cmd);
[DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
"@
    $N = [BotBarTab.Native]
    $A = [Windows.Automation.AutomationElement]
    $windows = New-Object Windows.Automation.PropertyCondition ($A::ClassNameProperty), 'CASCADIA_HOSTING_WINDOW_CLASS'
    $tabItems = New-Object Windows.Automation.PropertyCondition ($A::ControlTypeProperty), ([Windows.Automation.ControlType]::TabItem)
    function Get-Tabs {
        foreach ($w in $A::RootElement.FindAll('Children', $windows)) {
            foreach ($t in $w.FindAll('Descendants', $tabItems)) { [pscustomobject]@{ Window = $w; Tab = $t; Name = $t.Current.Name } }
        }
    }
    # Spinner glyphs and other decoration at the start of a title come and go; compare what follows.
    function Get-Plain([string]$s) { ($s -replace '^[^\p{L}\p{N}]+', '').Trim() }
    function Get-Title { $sb = New-Object Text.StringBuilder 1024; [void]$N::GetConsoleTitleW($sb, $sb.Capacity); $sb.ToString() }
    function Select-Tab($m) {
        $m.Tab.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
        $hwnd = [IntPtr]$m.Window.Current.NativeWindowHandle
        if ($N::IsIconic($hwnd)) { [void]$N::ShowWindow($hwnd, 9) }
        [void]$N::SetForegroundWindow($hwnd)
    }

    [void]$N::FreeConsole()
    if (-not $N::AttachConsole([uint32]$TargetPid)) { exit 3 }
    # A classic console window has no tabs. Terminals (Windows Terminal, VS Code) show a PseudoConsoleWindow.
    $class = New-Object Text.StringBuilder 256
    [void]$N::GetClassName($N::GetConsoleWindow(), $class, $class.Capacity)
    if ($class.ToString() -eq 'ConsoleWindowClass') { exit 4 }
    $title = Get-Title
    $plain = Get-Plain $title
    $hits = @(Get-Tabs | Where-Object { $plain -and (Get-Plain $_.Name) -eq $plain })
    if ($hits.Count -eq 1) { Select-Tab $hits[0]; exit 0 }

    $marker = 'BotBar-' + [guid]::NewGuid().ToString('N')
    [void]$N::SetConsoleTitleW($marker)
    try {
        $deadline = (Get-Date).AddMilliseconds(1000)
        while ((Get-Date) -lt $deadline) {
            $hit = @(Get-Tabs | Where-Object Name -eq $marker)
            if ($hit) { Select-Tab $hit[0]; exit 0 }
            Start-Sleep -Milliseconds 60
        }
    } finally {
        if ((Get-Title) -eq $marker) { [void]$N::SetConsoleTitleW($title) }
    }
    exit 4
} catch { [Console]::Error.WriteLine($_.Exception.Message); exit 5 }
'@
$script:tabFocus = @()   # helpers still looking for a tab

# Selects the Windows Terminal tab holding this process's console, after the window has already been
# brought up the usual way (which stays as it is when no tab matches). Runs in the background.
function Start-TabFocus($procId) {
    if (-not $procId -or -not (Get-Process WindowsTerminal -ErrorAction SilentlyContinue)) { return }
    # An earlier helper still looking is left to finish (it gives back a title it changed): stopping
    # it part way could leave the tab named BotBar-... It gives up within about two seconds.
    $command = "& { $tabHelper } $([int]$procId)"
    $si = New-Object Diagnostics.ProcessStartInfo "$env:windir\System32\WindowsPowerShell\v1.0\powershell.exe",
        ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ' + [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command)))
    $si.UseShellExecute = $false
    $si.CreateNoWindow = $true
    # Its output goes to pipes, so nothing it prints can end up in the session's terminal.
    $si.RedirectStandardOutput = $true
    $si.RedirectStandardError = $true
    try {
        $p = [Diagnostics.Process]::Start($si)
        [void]$p.StandardOutput.ReadToEndAsync()
        $p | Add-Member NoteProperty ErrorText $p.StandardError.ReadToEndAsync()
        # BotBar just had the click, so it may hand the helper the right to raise the terminal window.
        [void][BotBar.Native]::AllowSetForegroundWindow($p.Id)
        $script:tabFocus = @($script:tabFocus) + $p
    } catch { Write-ErrorLog "Couldn't look for the terminal tab: $($_.Exception.Message)" }
}

# Called every second: notes a helper that failed outright. Not finding a tab is normal.
function Receive-TabFocus {
    if (-not $script:tabFocus) { return }
    $done = @($script:tabFocus | Where-Object HasExited)
    $script:tabFocus = @($script:tabFocus | Where-Object { -not $_.HasExited })
    foreach ($p in $done) {
        if ($p.ExitCode -eq 5) { Write-ErrorLog "Couldn't select the terminal tab: $("$($p.ErrorText.Result)".Trim())" }
        $p.Dispose()
    }
}

function Get-ProcessTable {
    $procs = @{}
    foreach ($p in Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, CommandLine, CreationDate -ErrorAction SilentlyContinue) { $procs[[int]$p.ProcessId] = $p }
    $procs
}

# A WSL session's PID is a Linux one, so there's no Windows process to start from. Instead this
# brings up the window of a wsl.exe (or a distro launcher such as ubuntu.exe) for that distro:
# ones that name it come first, then plain "wsl" (which may be the default distro), newest first.
# With several windows on the same distro it can't tell which one holds the session.
function Show-WslTerminal($distro) {
    $procs = Get-ProcessTable
    $launcher = ($distro -replace '[^A-Za-z0-9]', '') + '.exe'
    $named = '(^|\s)(-d|--distribution)\s+"?' + [regex]::Escape($distro) + '"?(\s|$)'
    $candidates = foreach ($p in $procs.Values) {
        # Skip BotBar's own wsl.exe calls; its window is the notch.
        if ([int]$p.ParentProcessId -eq $PID) { continue }
        $rank = if ($p.Name -eq $launcher) { 0 }
                elseif ($p.Name -eq 'wsl.exe' -and "$($p.CommandLine)" -match $named) { 0 }
                elseif ($p.Name -eq 'wsl.exe' -and "$($p.CommandLine)" -notmatch '(^|\s)(-d|--distribution)\s') { 1 }
                else { continue }
        [pscustomobject]@{ Id = [int]$p.ProcessId; Rank = $rank; Started = $p.CreationDate }
    }
    foreach ($c in @($candidates | Sort-Object Rank, @{ Expression = 'Started'; Descending = $true })) {
        if (Show-Terminal $c.Id $procs) { return $c.Id }
    }
}

function Play-Sound($state) {
    if (-not $settings.Sound) { return }
    try { $players[$state].Play() } catch {}
}

# --- Animation ---
$easeOut = New-Object Windows.Media.Animation.ExponentialEase
$easeOut.Exponent = 5
function Move-To($target, $property, $to, $ms) {
    $a = New-Object Windows.Media.Animation.DoubleAnimation ([double]$to), ([TimeSpan]::FromMilliseconds($ms))
    $a.EasingFunction = $easeOut
    $target.BeginAnimation($property, $a)
}

# In a corner the open list takes the place of the dots, which only repeat the ones on its rows. An
# alert on its own leaves them. At once without a time.
function Set-Over($over, $ms = 0) {
    $to = [double][bool]$over
    if ($ms) {
        Move-To $body ([BotBar.Body]::OverProperty) $to $ms
        Move-To $summary ([Windows.UIElement]::OpacityProperty) (1 - $to) $(if ($over) { 160 } else { $ms })
    } else {
        $body.BeginAnimation([BotBar.Body]::OverProperty, $null); $body.Over = $to
        $summary.BeginAnimation([Windows.UIElement]::OpacityProperty, $null); $summary.Opacity = 1 - $to
    }
}

# The most height the rows of the list can have in the window. With more of them, it scrolls.
function Get-ListRoom {
    $closed = if ($script:edge -eq 'Top') { (Get-PillSize).Height } else { $pill.Padding.Top + $pill.Padding.Bottom }   # elsewhere the list covers the dots or is beside them
    $alert = if ($alertsPanel.Parent.Parent.Tag) { $alertsPanel.DesiredSize.Height } else { 0 }
    [math]::Max(60, $window.Height - $closed - $alert - $details.Margin.Top - $details.Margin.Bottom - 8)
}

# Each panel sits at full size inside a clipped box. Opening grows the box to fit while the
# content fades in, so the notch widens smoothly and the text never stretches or reflows.
# -Refit resizes an already-open box after its rows changed.
function Set-Open($panel, $open, [switch]$Refit) {
    if ($script:dragging) { return }   # Complete-Landing opens what should be open
    $box = $panel.Parent.Parent
    $open = [bool]$open
    $changed = [bool]$box.Tag -ne $open
    if (-not $changed -and -not ($Refit -and $open)) { return }
    $box.Tag = $open
    $w = 0; $h = 0
    if ($open) {
        $panel.UpdateLayout()   # or a list whose rows just changed still gives its old size below
        if ($panel -eq $details) {
            $details.MaxHeight = Get-ListRoom
            if ($changed) { $details.ScrollToTop() }
        }
        $panel.Measure((New-Object Windows.Size ([double]::PositiveInfinity), ([double]::PositiveInfinity)))
        $w = $panel.DesiredSize.Width; $h = $panel.DesiredSize.Height
        # The content keeps still at the edge the notch is on while the box opens away from it.
        $canvas = $panel.Parent
        $canvas.HorizontalAlignment = if ($script:edge -like '*Left') { 'Left' } elseif ($script:edge -like '*Right') { 'Right' } else { 'Center' }
        $canvas.VerticalAlignment = if ($script:edge -like 'Bottom*') { 'Bottom' } elseif ($script:edge -in 'Left', 'Right') { 'Center' } else { 'Top' }
        [Windows.Controls.Canvas]::SetLeft($panel, $(switch ("$($canvas.HorizontalAlignment)") { 'Left' { 0 } 'Right' { -$w } default { -$w / 2 } }))
        [Windows.Controls.Canvas]::SetTop($panel, $(switch ("$($canvas.VerticalAlignment)") { 'Top' { 0 } 'Bottom' { -$h } default { -$h / 2 } }))
    }
    $ms = if ($open) { 420 } else { 300 }
    Move-To $box ([Windows.FrameworkElement]::WidthProperty) $w $ms
    Move-To $box ([Windows.FrameworkElement]::HeightProperty) $h $ms
    if ($changed -and $panel -eq $details) { Set-Over ($open -and $summary.Corner) $ms }
    if ($changed) { Move-To $panel ([Windows.UIElement]::OpacityProperty) ([int]$open) $(if ($open) { 380 } else { 160 }) }
}
$alertsPanel.Opacity = 0
$details.Opacity = 0

$script:lastSignature = $null
$script:info   = @{}    # session id -> @{ State; TurnStart; Unseen }, remembered between refreshes
$script:alerts = @()    # sessions that just finished or started waiting, shown for a few seconds
$script:active = 0      # sessions in progress or waiting
$script:unseen = 0      # sessions that finished and have not been looked at
$script:lastActivity = [datetime]::UtcNow
function Update-Bar {
    $all = @(Get-Sessions)
    $now = [datetime]::UtcNow

    $present = @{}
    foreach ($s in $all) {
        $present[$s.Id] = $true
        $i = $script:info[$s.Id]
        if (-not $i) {
            $i = @{ State = $s.State; TurnStart = $(if ($s.State -ne 'done') { $s.Since }); Unseen = $false }
            $script:info[$s.Id] = $i
        } else {
            if ($s.State -eq 'busy') {
                if ($i.State -eq 'done') { $i.TurnStart = $s.Since }
                $i.Unseen = $false
            }
            if ($i.State -ne $s.State -and $s.State -ne 'busy') {
                if ($s.State -eq 'done') {
                    $i.Unseen = $true
                    if ($i.TurnStart) { $s.Took = Format-Span ($s.Since - $i.TurnStart) }
                }
                $s.Unseen = $i.Unseen
                $script:alerts = @($script:alerts | Where-Object { $_.Session.Id -ne $s.Id }) + @{ Session = $s; Until = $now.AddSeconds($alertSeconds) }
                Play-Sound $s.State
            }
            $i.State = $s.State
        }
        $s.Unseen = $i.Unseen
    }
    foreach ($id in @($script:info.Keys)) { if (-not $present[$id]) { $script:info.Remove($id) } }

    $script:alerts = @($script:alerts | Where-Object { $_.Until -gt $now })
    $script:active = @($all | Where-Object State -ne 'done').Count
    $script:unseen = @($all | Where-Object Unseen).Count

    # Activity = something running or waiting right now, or the most recent status change.
    if ($script:active -gt 0 -or $script:alerts) { $script:lastActivity = $now }
    else {
        $latest = ($all | Measure-Object Since -Maximum).Maximum
        if ($latest) {
            $changed = [DateTimeOffset]::FromUnixTimeMilliseconds([long]$latest).UtcDateTime
            if ($changed -gt $script:lastActivity) { $script:lastActivity = $changed }
        }
    }

    $sessions = @($all | Where-Object { $settings.ShowDone -or $_.State -ne 'done' } |
        Sort-Object @{ Expression = { $order.IndexOf($_.State) } }, @{ Expression = 'Since'; Descending = $true })
    $signature = (@($sessions | ForEach-Object { "$($_.State)|$($_.Unseen)|$($_.Name)|$($_.Age)|$($_.Reason)" }) +
                  @($script:alerts | ForEach-Object { "alert|$($_.Session.Id)|$($_.Session.State)" }) +
                  @("update|$($script:update.Version)|$($script:installing)")) -join "`n"
    if ($signature -eq $script:lastSignature) { return }
    $script:lastSignature = $signature

    # Alert rows are left in place while the panel closes, so it can animate shut.
    if ($script:alerts) {
        $alertsPanel.Children.Clear()
        foreach ($a in $script:alerts | Select-Object -Last $maxAlerts) { [void]$alertsPanel.Children.Add((New-Row $a.Session (Get-AlertStatus $a.Session))) }
    }

    $summary.Children.Clear()
    $rows.Children.Clear()

    if (-not $sessions) {
        [void]$summary.Children.Add((New-Dot 'none'))
        $text = if ($settings.ShowDone) { 'No sessions' } else { 'Nothing in progress' }
        [void]$rows.Children.Add((New-Text $text '#888888' '8,3,8,3'))
    } elseif ($sessions.Count -le $maxDots) {
        # One dot per session, in the same order as the list.
        foreach ($s in $sessions) {
            $dot = New-Dot (Get-Tone $s)
            $dot.Margin = '4,4,4,4'
            [void]$summary.Children.Add($dot)
        }
    } else {
        foreach ($state in $order) {
            $count = @($sessions | Where-Object State -eq $state).Count
            if (-not $count) { continue }
            $chip = New-Object Windows.Controls.StackPanel
            $chip.Orientation = 'Horizontal'
            $chip.Margin = Get-ChipMargin
            [void]$chip.Children.Add((New-Dot $state))
            [void]$chip.Children.Add((New-Text $count '#FFFFFF' '6,0,0,0'))
            [void]$summary.Children.Add($chip)
        }
    }

    Update-Padding

    foreach ($s in $sessions) { [void]$rows.Children.Add((New-Row $s (Get-Status $s))) }
    if ($script:update) { [void]$rows.Children.Add((New-UpdateRow)) }

    Set-Open $alertsPanel ($script:alerts -and $settings.AlertOpen) -Refit
    Set-Open $details $detailsBox.Tag -Refit
}

# --- Placement ---
# The edge of the screen the notch is on. While dragging it can differ from the saved one.
# BottomBarLeft is the left end of the taskbar, where the notch is small and BarLook is its shape.
$script:edge = 'Top'

function Get-Screen {
    $all = [System.Windows.Forms.Screen]::AllScreens
    $match = $all | Where-Object DeviceName -eq $settings.Monitor | Select-Object -First 1
    if ($match) { $match } else { [System.Windows.Forms.Screen]::PrimaryScreen }
}

function Get-Scale {   # screen pixels per WPF unit
    $source = [Windows.PresentationSource]::FromVisual($window)
    if ($source) { $source.CompositionTarget.TransformToDevice.M11 } else { 1 }
}

# The corner of the screen the notch bends round, or nothing when it is along the top or a side.
function Get-Corner($edge) { if ($edge -match '^(Top|Bottom)(Left|Right)$') { $edge } else { '' } }

# The space past the dots at the ends of the notch: snug around a few, a little more with every dot
# after that. Round a corner even a few need enough length for the dip between the halves.
function Get-End {
    if ($script:edge -eq 'BottomBarLeft') { return $(if ($summary.Heap) { 0 } else { 4 }) }   # as much as above and below
    $least = if (-not $summary.Corner -or -not $summary.Bent) { 7 } else { @{ 2 = 14; 3 = 15 }[$summary.Children.Count] }
    if (-not $least) { $least = 12 }
    [math]::Max($least, [math]::Min(13, $summary.Children.Count + 5))
}

# The space past the last dot in the taskbar. Out of the corner the curve cuts into it, so it takes
# more there to look as wide as the space before the first dot. A pile has its own space around it.
function Get-BarEnd { if ($summary.Heap) { 0 } elseif ($settings.BarLook -eq 'Pill') { 4 } else { 10 } }

# The space between the dots and the edge of the screen. Round a corner a few dots sit closer to it,
# which makes the halves thinner and the dip between them deeper.
function Get-Outer {
    if ($script:edge -eq 'BottomBarLeft') { return $(if ($summary.Heap) { 0 } else { 4 }) }
    $dots = $summary.Children.Count
    if ($summary.Corner -and $summary.Bent -and $summary.Children[0] -is [Windows.Shapes.Ellipse]) { [math]::Max(2, [math]::Min(5, $dots - 1)) } else { 5 }
}

# Space between the notch's border and its dots. On the sides it is the top layout turned a quarter,
# and in a corner the ends of the notch are to the right (or left) and below (or above).
function Get-PillPadding($edge, $faded) {
    if ($edge -eq 'BottomBarLeft') {   # small enough already when idle
        $around = Get-Outer
        return New-Object Windows.Thickness $around, $around, (Get-BarEnd), $around
    }
    $along, $outer, $inner = if ($faded) { ((Get-End) - 4), 2, 3 } else { (Get-End), (Get-Outer), 7 }
    switch ($edge) {
        'Left'        { New-Object Windows.Thickness $outer, $along, $inner, $along }
        'Right'       { New-Object Windows.Thickness $inner, $along, $outer, $along }
        'TopLeft'     { New-Object Windows.Thickness $outer, $outer, $along, $along }
        'TopRight'    { New-Object Windows.Thickness $along, $outer, $outer, $along }
        'BottomLeft'  { New-Object Windows.Thickness $outer, $along, $along, $outer }
        'BottomRight' { New-Object Windows.Thickness $along, $along, $outer, $outer }
        default       { New-Object Windows.Thickness $along, $outer, $along, $inner }
    }
}

# Only the corners away from the edges of the screen are round. The curve goes round the last dot.
function Get-PillRadius($edge) {
    $end = 8 + (Get-End)
    switch ($edge) {
        'Left'        { New-Object Windows.CornerRadius 0, $end, $end, 0 }
        'Right'       { New-Object Windows.CornerRadius $end, 0, 0, $end }
        'TopLeft'     { New-Object Windows.CornerRadius 0, 0, $end, 0 }
        'TopRight'    { New-Object Windows.CornerRadius 0, 0, 0, $end }
        'BottomLeft'  { New-Object Windows.CornerRadius 0, $end, 0, 0 }
        'BottomRight' { New-Object Windows.CornerRadius $end, 0, 0, 0 }
        # In the corner as round as it is high: a circle coming out of it
        'BottomBarLeft' {
            if ($summary.Heap) { New-Object Windows.CornerRadius 0, $summary.Round, 0, 0 }
            elseif ($settings.BarLook -eq 'Pill') { New-Object Windows.CornerRadius 12 }
            else { New-Object Windows.CornerRadius 0, 24, 0, 0 }
        }
        default       { New-Object Windows.CornerRadius 0, 0, $end, $end }
    }
}

function Get-ChipMargin { if (Get-Corner $script:edge) { '4,1,4,1' } elseif ($script:edge -in 'Left', 'Right') { '0,4,0,4' } else { '6,0,6,0' } }

# Lays the notch out for one edge or corner. On the sides the dots run down the edge and the lists
# open beside them. In a corner they bend round it and the lists open inside the bend, upwards at the
# bottom. In the taskbar they are a plain row, and the lists open upwards from it.
function Set-Edge($edge) {
    if ($edge -notin 'Left', 'Right', 'TopLeft', 'TopRight', 'BottomLeft', 'BottomRight', 'BottomBarLeft') { $edge = 'Top' }
    $summary.Heap = $edge -eq 'BottomBarLeft' -and $settings.BarLook -notin 'Line', 'Pill'
    if ($edge -eq $script:edge) { return }
    $script:edge = $edge
    $side = $edge -in 'Left', 'Right'
    $low = $edge -like 'Bottom*'
    $bar = $edge -eq 'BottomBarLeft'
    $corner = if ($bar) { 'BottomLeft' } else { Get-Corner $edge }
    $summary.Flat = $bar
    $summary.Corner = $corner; $body.Corner = $corner; $pill.Corner = $corner
    [Windows.Controls.DockPanel]::SetDock($summary, $(if ($side) { $edge } else { 'Top' }))
    $summary.Orientation = if ($side) { 'Vertical' } else { 'Horizontal' }
    foreach ($c in $summary.Children) { if ($c -is [Windows.Controls.StackPanel]) { $c.Margin = Get-ChipMargin } }
    $lists.HorizontalAlignment = if (-not $corner) { 'Stretch' } elseif ($corner -like '*Left') { 'Left' } else { 'Right' }
    $lists.VerticalAlignment = if ($side) { 'Center' } elseif (-not $corner) { 'Stretch' } elseif ($low) { 'Bottom' } else { 'Top' }
    Update-Padding
    $across = if ($edge -like '*Left') { 0 } elseif ($edge -like '*Right') { 1 } else { 0.5 }
    $down = if ($side) { 0.5 } elseif ($low) { 1 } else { 0 }
    $pill.RenderTransformOrigin = New-Object Windows.Point $across, $down
    # Animations hold on to the old edge's values until they are cleared.
    foreach ($p in 'X', 'Y') {
        $slide.BeginAnimation([Windows.Media.TranslateTransform]::"${p}Property", $null)
        $squeeze.BeginAnimation([Windows.Media.ScaleTransform]::"Scale${p}Property", $null)
    }
    $script:tucked = $false
    Set-Over ($detailsBox.Tag -and $corner)
    Set-Open $alertsPanel $alertsPanel.Parent.Parent.Tag -Refit
    Set-Open $details $detailsBox.Tag -Refit
}

# Fits the notch around the number of dots it has now.
function Update-Padding {
    $end = Get-End
    # The lists reach right to the ends; the space around their rows is part of them.
    $lists.Margin = switch ($script:edge) {
        'TopLeft'     { "0,0,-$end,-$end" }
        'TopRight'    { "-$end,0,0,-$end" }
        'BottomLeft'  { "0,-$end,-$end,0" }
        'BottomRight' { "-$end,-$end,0,0" }
        'BottomBarLeft' { "0,-$end,-$(Get-BarEnd),0" }
        'Top'         { "-$end,0,-$end,0" }
        default       { "0,-$end,0,-$end" }
    }
    # An even border round the rows, counting what the notch already has around the dots.
    $gap = 8; $dots = 4
    $rest = $gap - $(if ($summary.Corner) { Get-Outer } else { 7 })
    $around = switch ($script:edge) {
        'Left'        { "$dots,$gap,$rest,$gap" }
        'Right'       { "$rest,$gap,$dots,$gap" }
        'TopLeft'     { "$rest,$rest,$gap,$gap" }
        'TopRight'    { "$gap,$rest,$rest,$gap" }
        'BottomLeft'  { "$rest,$gap,$gap,$rest" }
        'BottomRight' { "$gap,$gap,$rest,$rest" }
        'BottomBarLeft' { "$rest,$gap,$gap,$rest" }
        default       { "$gap,$dots,$gap,$rest" }
    }
    $alertsPanel.Margin = $around; $details.Margin = $around
    $pill.CornerRadius = Get-PillRadius $script:edge
    $pill.BeginAnimation([Windows.Controls.Border]::PaddingProperty, $null)
    $pill.Padding = Get-PillPadding $script:edge $script:faded
}

# The size of the closed notch as it is laid out now, in WPF units.
function Get-PillSize {
    $window.UpdateLayout()
    $pad = Get-PillPadding $script:edge $false
    New-Object Windows.Size ($summary.DesiredSize.Width + $pad.Left + $pad.Right), ($summary.DesiredSize.Height + $pad.Top + $pad.Bottom)
}

# The piece to cut out of a closed notch of this size, so that it bends round its corner.
function Get-PillCut($size) {
    if (-not $summary.Corner -or -not $summary.Bent) { return New-Object Windows.Point 0, 0 }
    $outer = Get-Outer
    $around = $outer + [BotBar.Skin]::Inner($outer)
    New-Object Windows.Point ($size.Width - $summary.Column - $around), ($size.Height - $summary.Row - $around)
}

# Where a notch goes when dragged here: its edge, and how far along that its centre sits (0 to 1).
# $cursor picks the edge and $centre, the middle of the notch, the place on it. With snapping off
# that is always the top. $current has a small head start, so it doesn't flicker between two edges.
# (The limits here are decimals because [math]::Min(1, 0.7) picks the whole-number version: 1.)
function Get-DragMount($cursor, $centre, $bounds, $area, $scale, $snap, $current) {
    $across = [math]::Max(0.0, [math]::Min(1.0, ($centre.X - $bounds.X) / $bounds.Width))
    if (-not $snap) { return @{ Edge = 'Top'; Offset = [math]::Round($across, 4) } }
    $left  = $cursor.X - $bounds.X
    $right = $bounds.X + $bounds.Width - $cursor.X
    $top   = $cursor.Y - $bounds.Y
    $below = $bounds.Y + $bounds.Height - $cursor.Y
    $side  = if ($left -le $right) { 'Left' } else { 'Right' }
    $near  = [math]::Min($left, $right)
    foreach ($end in @(@('Top', $top), @('Bottom', $below))) {
        $reach = $scale * $(if ($current -eq "$($end[0])$side") { 130 } else { 100 })
        if ($near -lt $reach -and $end[1] -lt $reach) { return @{ Edge = "$($end[0])$side"; Offset = 0.5 } }
    }
    $lead = 40 * $scale
    $edge = if ($near - $(if ($current -eq $side) { $lead } else { 0 }) -lt $top - $(if ($current -eq 'Top') { $lead } else { 0 })) { $side } else { 'Top' }
    if ($edge -eq 'Top') { $at = $across; $length = $bounds.Width }
    else { $at = [math]::Max(0.0, [math]::Min(1.0, ($centre.Y - $area.Y) / $area.Height)); $length = $area.Height }
    if ([math]::Abs($at - 0.5) * $length -lt 24 * $scale) { $at = 0.5 }   # drawn to the middle
    @{ Edge = $edge; Offset = [math]::Round($at, 4) }
}

# The centre, in screen pixels, of a closed notch of this size in that place. The sides keep to
# the work area, which leaves the taskbar clear; the corners are the real ones, over the taskbar.
# In the taskbar it is halfway up, 4 units in. A taskbar that hides itself, or isn't on this screen,
# takes up no room: then it sits just as far from the bottom.
function Get-MountCentre($edge, $offset, $size, $bounds, $area, $scale) {
    $w = $size.Width * $scale; $h = $size.Height * $scale
    if ($edge -eq 'BottomBarLeft' -and $settings.BarLook -eq 'Pill') {
        $bottom = $bounds.Y + $bounds.Height
        $bar = $bottom - $area.Y - $area.Height
        if ($bar -lt $h) { $bar = $h + 8 * $scale }
        return New-Object Windows.Point ($bounds.X + 4 * $scale + $w / 2), ($bottom - $bar / 2)
    }
    $minX = $bounds.X + $w / 2; $maxX = $bounds.X + $bounds.Width - $w / 2
    $minY = $area.Y + $h / 2;   $maxY = $area.Y + $area.Height - $h / 2
    $x = if ($edge -like '*Left') { $minX } elseif ($edge -like '*Right') { $maxX }
         else { [math]::Max($minX, [math]::Min($maxX, $bounds.X + $bounds.Width * $offset)) }
    $y = if ($edge -like 'Top*') { $bounds.Y + $h / 2 } elseif ($edge -like 'Bottom*') { $bounds.Y + $bounds.Height - $h / 2 }
         else { [math]::Max($minY, [math]::Min($maxY, $area.Y + $area.Height * $offset)) }
    New-Object Windows.Point $x, $y
}

# Places something of this size centred on $centre in a window of length $span kept between $from and
# $from+$room. Gives the window's start and the anchor: how the space left over is shared out, 0 to
# $span. In the middle the notch grows evenly both ways; at an end it grows away from that end.
function Get-Anchor($centre, $size, $span, $from, $room) {
    $start = [math]::Max([double]$from, [math]::Min([double]($from + $room - $span), $centre - $span / 2))
    $anchor = if ($size -ge $span) { $span / 2 } else { ($centre - $start - $size / 2) / (1 - $size / $span) }
    @{ Start = $start; Anchor = [math]::Max(0.0, [math]::Min([double]$span, $anchor)) }
}

function New-Star($share) { New-Object Windows.GridLength $share, ([Windows.GridUnitType]::Star) }

# Put the notch where the settings say. Position is Center, or Custom with Offset. Left and Right,
# 48 units in from the ends of the top, come from older versions.
function Set-Position([switch]$Landing) {
    if ($script:dragging -and -not $Landing) { return }
    $scale = Get-Scale
    $screen = Get-Screen
    if (-not $screen) { return }
    $script:placedOn = "$($screen.DeviceName) $($screen.Bounds) $($screen.WorkingArea)"
    $b = $screen.Bounds; $area = $screen.WorkingArea
    Set-Edge $(if ($settings.Taskbar) { 'BottomBarLeft' } elseif ($settings.Snap) { $settings.Edge } else { 'Top' })
    Update-Padding   # the looks in the taskbar are the same edge with another shape
    $size = Get-PillSize
    $offset = if ($settings.Position -eq 'Custom') { $settings.Offset } else { 0.5 }
    $spot = Get-MountCentre $script:edge $offset $size $b $area $scale
    if ($script:edge -eq 'Top') {
        if ($settings.Position -eq 'Left') { $spot.X = $b.X + (48 + $size.Width / 2) * $scale }
        if ($settings.Position -eq 'Right') { $spot.X = $b.X + $b.Width - (48 + $size.Width / 2) * $scale }
    }
    $tall = if ($script:edge -in 'Left', 'Right') { $area } else { $b }
    $height = [math]::Min([double]$windowHeight, $tall.Height / $scale)
    # The space around it in the taskbar stays outside the window, so it keeps still there as it grows.
    $gapX = $gapY = 0
    if ($script:edge -eq 'BottomBarLeft') {
        $gapX = ($spot.X - $b.X) / $scale - $size.Width / 2
        $gapY = ($b.Y + $b.Height - $spot.Y) / $scale - $size.Height / 2
        $height = [math]::Min($height, $b.Height / $scale - $gapY)
    }
    $script:gap = @{ X = $gapX; Y = $gapY; Bar = ($b.Y + $b.Height - $area.Y - $area.Height) / $scale }
    $h = Get-Anchor ($spot.X / $scale) $size.Width $windowWidth ($b.X / $scale + $gapX) ($b.Width / $scale - $gapX)
    $v = Get-Anchor ($spot.Y / $scale) $size.Height $height ($tall.Y / $scale) ($tall.Height / $scale - $gapY)
    $window.Height = $height
    $window.Left = $h.Start
    $window.Top = $v.Start
    $padLeft.Width = New-Star $h.Anchor
    $padRight.Width = New-Star ($windowWidth - $h.Anchor)
    $padTop.Height = New-Star $v.Anchor
    $padBottom.Height = New-Star ($height - $v.Anchor)
}

# Called every second: puts the notch back in place when its screen is plugged in, unplugged, moved
# or changes resolution.
$script:placedOn = $null
$script:gap = @{ X = 0; Y = 0; Bar = 0 }   # between the notch and the edges of the screen, and the height of the taskbar
function Update-Screen {
    $screen = Get-Screen
    if ($screen -and "$($screen.DeviceName) $($screen.Bounds) $($screen.WorkingArea)" -ne $script:placedOn) { Set-Position }
}

# True when the app in front on the screen with these bounds is fullscreen: a game, a video, a
# slideshow. It needn't have the focus, so clicking on another screen, or presenting with the notes
# on one, changes nothing. $windows come front to back, as GetWindows gives them.
function Test-ScreenCovered($windows, $bounds) {
    foreach ($w in $windows) {
        if ($w.Overlay -and -not $w.Foreground) { continue }
        $covers = $w.Left -le $bounds.Left -and $w.Top -le $bounds.Top -and $w.Right -ge $bounds.Right -and $w.Bottom -ge $bounds.Bottom
        if ($covers -and $w.Class -notin 'Progman', 'WorkerW') {
            # Where there is no taskbar a maximised window covers the screen too, but its frame
            # hangs over the edges; a fullscreen one fits exactly.
            return -not ($w.Maximized -and $w.Top -lt $bounds.Top)
        }
        # The taskbar, a volume popup, a picture-in-picture video: above everything, but not the app in front
        if ($w.Topmost) { continue }
        # Anything else on this screen is the app in front (or the desktop). A maximised window on
        # the next screen hangs over by a few pixels, which doesn't count.
        $across = [math]::Min($w.Right, $bounds.Right) - [math]::Max($w.Left, $bounds.Left)
        $down   = [math]::Min($w.Bottom, $bounds.Bottom) - [math]::Max($w.Top, $bounds.Top)
        if ($across -gt 40 -and $down -gt 40) { return $false }
    }
    $false
}

function Test-Fullscreen {
    $screen = Get-Screen
    [bool]($screen -and (Test-ScreenCovered ([BotBar.Native]::GetWindows($PID)) $screen.Bounds))
}

# Tucking: the notch narrows and slides off its edge of the screen (and back). From a corner it slides
# out diagonally, as it is, and in the taskbar it sinks away.
$squeeze = New-Object Windows.Media.ScaleTransform
$slide   = New-Object Windows.Media.TranslateTransform
$tuck    = New-Object Windows.Media.TransformGroup
$tuck.Children.Add($squeeze); $tuck.Children.Add($slide)
$pill.RenderTransform = $tuck
$pill.RenderTransformOrigin = '0.5,0'   # Set-Edge changes it
$script:tucked = $false
function Set-Tucked($away) {
    if ($script:tucked -eq $away) { return }
    $script:tucked = $away
    $time = [TimeSpan]::FromMilliseconds($(if ($away) { 450 } else { 220 }))
    $ease = New-Object Windows.Media.Animation.CubicEase
    $ease.EasingMode = if ($away) { 'EaseIn' } else { 'EaseOut' }
    $corner = Get-Corner $script:edge
    $bar = $script:edge -eq 'BottomBarLeft'
    $offX = $pill.ActualWidth - $pill.CutX + 4
    $offY = $pill.ActualHeight - $pill.CutY + 4
    if ($script:edge -like '*Left') { $offX = -$offX }
    if ($script:edge -like 'Top*') { $offY = -$offY }
    $moves = @()
    if ($corner -or $script:edge -in 'Left', 'Right') { $moves += , @($slide, [Windows.Media.TranslateTransform]::XProperty, $offX, 0) }
    if ($corner -or $bar -or $script:edge -eq 'Top') { $moves += , @($slide, [Windows.Media.TranslateTransform]::YProperty, $offY, 0) }
    if (-not $corner -and -not $bar) {
        $narrow = if ($script:edge -eq 'Top') { [Windows.Media.ScaleTransform]::ScaleXProperty } else { [Windows.Media.ScaleTransform]::ScaleYProperty }
        $moves += , @($squeeze, $narrow, 0.3, 1)
    }
    foreach ($m in $moves) {
        $a = New-Object Windows.Media.Animation.DoubleAnimation ([double]$(if ($away) { $m[2] } else { $m[3] })), $time
        $a.EasingFunction = $ease
        $m[0].BeginAnimation($m[1], $a)
    }
}

# Back to the top of the topmost windows. (Setting Topmost again is a no-op in WPF.)
function Set-OnTop {
    $hwnd = (New-Object Windows.Interop.WindowInteropHelper $window).Handle
    # HWND_TOPMOST; SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE
    [void][BotBar.Native]::SetWindowPos($hwnd, [IntPtr]::new(-1), 0, 0, 0, 0, 0x13)
}

# In a bottom corner, or kept in the taskbar, the notch lies over the taskbar, which is topmost too and comes to the front
# when it is used.
function Update-OverTaskbar {
    if ($script:edge -notlike 'Bottom*' -or $script:hidden -or $menu.IsOpen -or $script:dragging) { return }
    $hwnd = (New-Object Windows.Interop.WindowInteropHelper $window).Handle
    if ([BotBar.Native]::UnderTaskbar($hwnd)) { Set-OnTop }
}

# Hidden under fullscreen apps; small and dim while nothing is in progress, waiting or unseen;
# tucked away entirely once nothing has happened for a while. Hovering always brings it back.
$script:hidden = $false
$script:near = $false     # the cursor is over it, or was a moment ago
$script:faded = $false
function Update-Look {
    $fullscreen = -not $menu.IsOpen -and (Test-Fullscreen)
    $script:hidden = $settings.HideFullscreen -and $fullscreen
    if (-not $script:dragging) { $window.Opacity = if ($script:hidden) { 0 } else { 1 } }
    # A fullscreen app that takes the foreground can end up above us even though we are topmost.
    if ($fullscreen -and -not $script:hidden) { Set-OnTop }
    $resting = $script:active -eq 0 -and $script:unseen -eq 0 -and -not $script:alerts -and
               -not $detailsBox.Tag -and -not $menu.IsOpen -and -not $script:dragging
    $faded = [bool]($settings.FadeIdle -and $resting)
    if ($faded -ne $script:faded) {
        $script:faded = $faded
        Move-To $pill ([Windows.UIElement]::OpacityProperty) $(if ($faded) { 0.45 } else { 1 }) 300
        $pad = New-Object Windows.Media.Animation.ThicknessAnimation (Get-PillPadding $script:edge $faded), ([TimeSpan]::FromMilliseconds(300))
        $pad.EasingFunction = $easeOut
        $pill.BeginAnimation([Windows.Controls.Border]::PaddingProperty, $pad)
    }

    # BOTBAR_TUCK_SECONDS shortens the wait, for testing.
    $limit = if ($env:BOTBAR_TUCK_SECONDS) { [double]$env:BOTBAR_TUCK_SECONDS } else { 60 * $settings.HideAfterMinutes }
    Set-Tucked ($resting -and -not $script:near -and $limit -gt 0 -and ([datetime]::UtcNow - $script:lastActivity).TotalSeconds -ge $limit)
}

# --- Dragging ---
# A floater takes the notch's place while it moves, so the notch itself is hidden from the moment
# the floater has taken over ("Lifted") until it has flown to where it was dropped ("Landed").
$script:dragStart = $null
$script:dragging = $false
$script:drag = $null      # @{ Held; Lifted; Dropped; GrabX; GrabY; Mount; Screen; Stuck }

function New-Floater($fill, $line, [switch]$Face) {
    [xml]$x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Title="BotBar"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" xmlns:bar="clr-namespace:BotBar;assembly=BOTBAR"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent" Topmost="True" ShowInTaskbar="False"
        ShowActivated="False" ResizeMode="NoResize" IsHitTestVisible="False" UseLayoutRounding="True"
        Left="-32000" Top="-32000" Width="300" Height="300">
  <bar:Skin x:Name="Pill" HorizontalAlignment="Center" VerticalAlignment="Center">
    <Rectangle Name="Face" HorizontalAlignment="Center" VerticalAlignment="Center"/>
  </bar:Skin>
</Window>
'@.Replace('assembly=BOTBAR', "assembly=$([BotBar.Skin].Assembly.GetName().Name)")
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $x))
    $p = $w.FindName('Pill'); $f = $w.FindName('Face')
    $p.Background = $brushes.ConvertFromString($fill)
    if ($line) { $p.BorderBrush = $brushes.ConvertFromString($line); $p.BorderThickness = 1.5 }
    if ($Face) {
        # A live picture of the notch's own dots, so they pulse on without a jump
        $f.Fill = New-Object Windows.Media.VisualBrush $summary
        $f.Fill.Stretch = 'None'
    }
    @{ Pill = $p; Face = $f; Motion = New-Object BotBar.Floater $w, $p, $f }
}

# Made once the notch is on screen, so the first drag doesn't have to wait for them.
function Initialize-Dragging {
    $script:ghost = New-Floater '#334DA3FF' '#B34DA3FF'
    $script:carrier = New-Floater '#F2000000' -Face
    $script:ghost.Motion.Behind = $script:carrier.Motion
    $script:carrier.Motion.Add_Lifted({ Complete-Lift })
    $script:carrier.Motion.Add_Moved({ Update-Drag })
    $script:carrier.Motion.Add_Dropped({ Stop-Drag })
    $script:carrier.Motion.Add_Landed({ Complete-Landing })
    # Code is slow the first time it runs, which would show as a hitch in the first drag. So run it
    # now: once through the placing, and a few unseen frames of the outline, far off-screen.
    $b = (Get-Screen).Bounds
    $size = Get-PillSize
    foreach ($snap in $false, $true) { $mount = Get-DragMount $b.Location $b.Location $b $b 1 $snap 'Top' }
    [void](Get-MountCentre $mount.Edge $mount.Offset $size $b $b 1)
    $script:ghost.Motion.Lift(-32000, -32000, $size.Width, $size.Height, (Get-PillRadius 'TopLeft'), 'TopLeft', (New-Object Windows.Point 20, 20), 0, 1)
    $script:ghost.Motion.Fade()
}

# Swap the notch for the floater, which starts out as big as the notch is now, open or not, and
# shrinks to the closed size under the cursor.
function Start-Drag([switch]$Held) {
    if ($script:dragging -or $script:carrier.Motion.Active) { return $false }
    $scale = Get-Scale
    $size = Get-PillSize
    $at = $slot.TransformToAncestor($window).Transform((New-Object Windows.Point 0, 0))
    $x = ($window.Left + $at.X + $slot.ActualWidth / 2) * $scale
    $y = ($window.Top + $at.Y + $slot.ActualHeight / 2) * $scale
    $c = [System.Windows.Forms.Cursor]::Position
    $script:drag = @{
        Held = [bool]$Held; Lifted = $false; Dropped = -not $Held; Mount = $null; Screen = $null; Stuck = $true
        GrabX = [math]::Max(-0.4, [math]::Min(0.4, ($c.X - $x) / ($size.Width * $scale)))
        GrabY = [math]::Max(-0.4, [math]::Min(0.4, ($c.Y - $y) / ($size.Height * $scale)))
    }
    $script:dragging = $true
    Set-Face $size
    $radius = if ($pill.Rounded) { New-Object Windows.CornerRadius 0, $pill.Rounded, 0, 0 } else { $pill.CornerRadius }
    $script:carrier.Motion.Lift($x, $y, $slot.ActualWidth, $slot.ActualHeight, $radius, $pill.Corner, (New-Object Windows.Point $pill.CutX, $pill.CutY), 1, $scale)
    if ($Held) { $script:carrier.Motion.Hold() }
    $true
}

function Set-Face($size) {
    $pad = Get-PillPadding $script:edge $false
    $script:carrier.Pill.Padding = $pad
    $script:carrier.Face.Width = $size.Width - $pad.Left - $pad.Right
    $script:carrier.Face.Height = $size.Height - $pad.Top - $pad.Bottom
}

# The floater is showing: hide the notch and close its lists at once. From here it can be laid out
# for another edge without anyone seeing.
function Complete-Lift {
    $script:drag.Lifted = $true
    $window.Opacity = 0
    foreach ($panel in $alertsPanel, $details) {
        $box = $panel.Parent.Parent
        $box.Tag = $false
        $box.BeginAnimation([Windows.FrameworkElement]::WidthProperty, $null)
        $box.BeginAnimation([Windows.FrameworkElement]::HeightProperty, $null)
        $panel.BeginAnimation([Windows.UIElement]::OpacityProperty, $null)
    }
    Set-Over $false
    Update-Look   # leaves the dimmed idle state
    if ($script:drag.Held) { Update-Drag }
    if ($script:drag.Dropped) { Start-Landing }
}

# The cursor moved: the floater follows it, but sticks to a place it could be dropped in once close.
# Until then an outline shows where it would go.
function Update-Drag {
    $d = $script:drag
    $scale = Get-Scale
    $c = New-Object Drawing.Point $script:carrier.Motion.CursorX, $script:carrier.Motion.CursorY
    $d.Screen = [System.Windows.Forms.Screen]::FromPoint($c)
    $b = $d.Screen.Bounds; $area = $d.Screen.WorkingArea
    $size = Get-PillSize
    $centre = New-Object Windows.Point ($c.X - $d.GrabX * $size.Width * $scale), ($c.Y - $d.GrabY * $size.Height * $scale)
    # Kept in the taskbar, it can only go to the one on another screen.
    $d.Mount = if ($settings.Taskbar) { @{ Edge = 'BottomBarLeft' } } else { Get-DragMount $c $centre $b $area $scale $settings.Snap $script:edge }
    if ($d.Mount.Edge -ne $script:edge) {
        $was = "$($summary.Orientation) $($summary.Corner)"
        Set-Edge $d.Mount.Edge
        $size = Get-PillSize
        if ("$($summary.Orientation) $($summary.Corner)" -ne $was) { $script:carrier.Motion.Refresh() }
    }
    Set-Face $size
    $spot = Get-MountCentre $d.Mount.Edge $d.Mount.Offset $size $b $area $scale
    # Pushed past the edge of the screen counts as up against it.
    $halfX = $size.Width * $scale / 2; $halfY = $size.Height * $scale / 2
    $nearX = [math]::Max($b.X + $halfX, [math]::Min($b.X + $b.Width - $halfX, $centre.X))
    $nearY = [math]::Max($b.Y + $halfY, [math]::Min($b.Y + $b.Height - $halfY, $centre.Y))
    $away = [math]::Sqrt([math]::Pow($nearX - $spot.X, 2) + [math]::Pow($nearY - $spot.Y, 2))
    # Pulling it off takes a little more than putting it on.
    $d.Stuck = -not ($settings.Snap -or $settings.Taskbar) -or $away -lt $scale * $(if ($d.Stuck) { 70 } else { 50 })
    $radius = Get-PillRadius $script:edge
    $corner = $summary.Corner; $cut = Get-PillCut $size
    if ($d.Stuck) {
        $script:carrier.Motion.Shape($size.Width, $size.Height, $radius, $corner, $cut)
        $script:carrier.Motion.Aim($spot.X, $spot.Y, 38)
        $script:ghost.Motion.Fade()
    } else {
        $round = New-Object Windows.CornerRadius ([math]::Min($size.Width - $cut.X, $size.Height - $cut.Y) / 2)
        $script:carrier.Motion.Shape($size.Width, $size.Height, $round, $corner, $cut)
        $script:carrier.Motion.Follow($d.GrabX, $d.GrabY, 60)
        $script:ghost.Motion.Glide($spot.X, $spot.Y, $size.Width, $size.Height, $radius, $corner, $cut, $scale)
    }
}

function Stop-Drag {
    $script:drag.Dropped = $true
    if ($script:drag.Lifted) { Update-Drag; Start-Landing }   # otherwise Complete-Lift does it
}

# Dropped: put the hidden notch in its new place and fly the floater there.
function Start-Landing {
    $d = $script:drag
    if ($d.Mount) {
        $settings.Monitor = $d.Screen.DeviceName
        if (-not $settings.Taskbar) {
            $settings.Edge = $d.Mount.Edge
            $settings.Position = 'Custom'
            $settings.Offset = $d.Mount.Offset
        }
        Save-Settings
    }
    Set-Position -Landing
    Set-OnTop   # still unseen, so the taskbar can't flash over it when it appears
    $size = Get-PillSize
    Set-Face $size
    $scale = Get-Scale
    $at = $slot.TransformToAncestor($window).Transform((New-Object Windows.Point 0, 0))
    $script:ghost.Motion.Fade()
    $script:carrier.Motion.Shape($size.Width, $size.Height, (Get-PillRadius $script:edge), $summary.Corner, (Get-PillCut $size))
    $script:carrier.Motion.Land(($window.Left + $at.X + $slot.ActualWidth / 2) * $scale, ($window.Top + $at.Y + $slot.ActualHeight / 2) * $scale, 24)
}

function Complete-Landing {
    $script:dragging = $false
    $script:drag = $null
    if ($pill.IsMouseCaptured) { $pill.ReleaseMouseCapture() }
    Update-Look
    $script:lastSignature = $null
    Update-Bar     # opens an alert that came in on the way
}

# Moves the notch to where the settings now say, the same way a drop does.
function Move-Notch {
    if (-not (Start-Drag)) { Set-Position }
}

$script:pressed = $false   # the mouse button went down on the notch, and it hasn't become a drag
$pill.Add_MouseLeftButtonDown({
    $script:pressed = $true
    if (-not $settings.Locked) { $script:dragStart = [System.Windows.Forms.Cursor]::Position }
})
$pill.Add_MouseMove({
    if ($_.LeftButton -ne 'Pressed') { $script:pressed = $false }
    if ($script:dragging -or -not $script:dragStart) { return }
    if ($_.LeftButton -ne 'Pressed') { $script:dragStart = $null; return }
    $c = [System.Windows.Forms.Cursor]::Position
    if ([math]::Abs($c.X - $script:dragStart.X) + [math]::Abs($c.Y - $script:dragStart.Y) -lt 5) { return }
    # Capturing the mouse also keeps the release from counting as a click on a session row.
    if (Start-Drag -Held) { $script:dragStart = $null; $script:pressed = $false; [void]$pill.CaptureMouse() }
})
$pill.Add_MouseLeftButtonUp({
    $script:dragStart = $null
    if ($pill.IsMouseCaptured) { $pill.ReleaseMouseCapture() }
    $click = $script:pressed
    $script:pressed = $false
    # Clicks on the rows are theirs. Moving off the open list closes it too, as when it opens by hovering.
    if ($click -and $settings.ClickOpen -and -not $script:dragging -and -not $details.IsMouseOver -and -not $alertsPanel.IsMouseOver) {
        Set-Open $details (-not $detailsBox.Tag)
        Update-Look
    }
})

# --- Bug reports: a small window that sends a log, with an optional note and email, to nvnx.dev ---
# BOTBAR_BUG_API points it somewhere else, for testing with a fake server.
$bugReportApi  = if ($env:BOTBAR_BUG_API) { $env:BOTBAR_BUG_API } else { 'https://nvnx.dev/api/bug-report' }
$bugMessageMax = 4000      # characters
$bugContactMax = 200
$bugLogMax     = 60000
$bugBodyMax    = 100000    # bytes
$script:report       = $null   # the open report window and its controls
$script:reportDraft  = $null   # note and email, kept if the window is closed while sending
$script:reportSend   = $null   # the send running in the background

# Takes the profile path, account name and computer name out of text that leaves the PC.
function Hide-Names([string]$text) {
    if (-not $text) { return $text }
    $homes = @(@($env:USERPROFILE, [Environment]::GetFolderPath('UserProfile')) |
        Where-Object { $_ -and $_.Length -gt 3 } | ForEach-Object { $_.TrimEnd('\', '/') } |
        Select-Object -Unique | Sort-Object { $_.Length } -Descending)
    foreach ($h in $homes) {
        # As written, with forward slashes, and with doubled backslashes as JSON writes it
        foreach ($form in $h, ($h -replace '\\', '/'), ($h -replace '\\', '\\')) {
            $text = [regex]::Replace($text, [regex]::Escape($form), '<profile>', 'IgnoreCase')
        }
    }
    # Other spellings of a user folder, such as the short NAME~1 form
    $text = [regex]::Replace($text, '(?i)\b(users(?:\\{1,2}|/))[^\\/\r\n"''<>:]+', '$1<user>')
    $names = @(@{ Name = $env:USERNAME; As = '<user>' })
    foreach ($h in $homes) { $names += @{ Name = (Split-Path $h -Leaf); As = '<user>' } }
    $names += @{ Name = $env:COMPUTERNAME; As = '<computer>' }, @{ Name = $env:USERDOMAIN; As = '<computer>' }
    foreach ($n in $names) {
        if ("$($n.Name)".Length -gt 1) {
            $text = [regex]::Replace($text, '(?<![^\W_])' + [regex]::Escape($n.Name) + '(?![^\W_])', $n.As, 'IgnoreCase')
        }
    }
    $text
}

# BotBar, Windows and display details, then the end of the error log.
function Get-ReportLog {
    $build = if ($portable) { 'portable exe' } elseif ($exeInstall) { 'installed exe' } else { 'script' }
    $lines = @("BotBar $version ($build)")
    $os = [Environment]::OSVersion.Version
    try {
        $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
        $number = [int]$cv.CurrentBuildNumber
        $lines += "Windows $(if ($number -ge 22000) { 11 } else { $os.Major }) $($cv.DisplayVersion) (version $($os.Major).$($os.Minor).$number.$($cv.UBR))"
    } catch { $lines += "Windows (version $os)" }
    try { $lines += 'Display scale: {0}%' -f [math]::Round([Windows.Media.VisualTreeHelper]::GetDpi($window).DpiScaleX * 100) } catch {}
    $screens = @([System.Windows.Forms.Screen]::AllScreens)
    $lines += "Monitors: $($screens.Count)"
    $i = 0
    foreach ($s in $screens) {
        $i++
        $b = $s.Bounds
        $lines += "  ${i}: $($b.Width)x$($b.Height) at $($b.X),$($b.Y)$(if ($s.Primary) { ' (primary)' })"
    }
    $codex = try { if (Test-CodexHooks) { 'on' } else { 'off' } } catch { 'unknown' }
    $lines += "Position: $(if ($settings.Taskbar) { 'taskbar, else ' })$($settings.Edge) $($settings.Position); updates: $($settings.UpdateMode); Claude tracking: $(if ($settings.Claude) { 'on' } else { 'off' }); Codex tracking: $codex; WSL tracking: $(if (-not (Test-WslInstalled)) { 'no WSL' } elseif ($settings.Wsl) { 'on' } else { 'off' })"
    $lines += '', '--- error log ---'
    $head = ($lines -join "`n") + "`n"
    $errors = ''
    if (Test-Path -LiteralPath $errorLogPath) {
        try { $errors = [IO.File]::ReadAllText($errorLogPath) } catch { $errors = '(the error log could not be read)' }
    }
    # Names are hidden before trimming, so a cut can't leave half a path unrecognised
    $errors = Hide-Names $errors
    if (-not "$errors".Trim()) { $errors = 'no errors logged' }
    $room = $bugLogMax - $head.Length
    if ($errors.Length -gt $room) { $errors = $errors.Substring($errors.Length - $room) }
    $head + $errors
}

# The JSON to send, as UTF-8. The oldest log text is dropped if it is too large.
function New-ReportBody($message, $log, $contact) {
    $mark = "--- error log ---`n"
    $ver = "$version"
    if ($ver.Length -gt 40) { $ver = $ver.Substring(0, 40) }
    while ($true) {
        $json = [ordered]@{ app = 'BotBar'; version = $ver; message = $message; log = $log; contact = $contact } | ConvertTo-Json -Compress
        $bytes = [Text.Encoding]::UTF8.GetBytes($json)
        if ($bytes.Length -le $bugBodyMax -or -not $log) { return ,$bytes }
        # A character is at most 6 bytes of JSON, so this never drops too much
        $cut = [math]::Max(1, [math]::Floor(($bytes.Length - $bugBodyMax) / 6))
        $at = $log.IndexOf($mark)
        $from = if ($at -ge 0) { $at + $mark.Length } else { 0 }
        if ($log.Length - $from -gt $cut) { $log = $log.Substring(0, $from) + $log.Substring($from + $cut) }
        elseif ($log.Length -gt $cut) { $log = $log.Substring($cut) }
        else { $log = '' }
    }
}

# Posts the report on a background runspace so the bar never freezes; a timer on the
# report window collects the answer. Gives '' once the server has accepted it, else text to show.
function Start-ReportSend($bytes) {
    $ps = [powershell]::Create()
    [void]$ps.AddScript({
        param($url, $body, $agent)
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        function Read-Reply($response) {
            try {
                $reader = New-Object IO.StreamReader ($response.GetResponseStream(), [Text.Encoding]::UTF8)
                try { $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Close() }
            } catch { $null }
        }
        function Get-ServerError($reply) {
            $e = $reply.error
            if ($e -is [string] -and $e.Trim()) { $e = $e.Trim(); if ($e.Length -gt 300) { $e.Substring(0, 300) } else { $e } }
        }
        try {
            $req = [Net.HttpWebRequest]::Create($url)
            $req.Method = 'POST'
            $req.ContentType = 'application/json'
            $req.UserAgent = $agent
            $req.Timeout = 20000
            $req.ReadWriteTimeout = 20000
            $req.ContentLength = $body.Length
            $stream = $req.GetRequestStream()
            $stream.Write($body, 0, $body.Length)
            $stream.Close()
            $res = $req.GetResponse()
            try { $code = [int]$res.StatusCode; $reply = Read-Reply $res } finally { $res.Close() }
            if ($code -eq 201 -and $reply.ok -is [bool] -and $reply.ok) { return @{ Error = '' } }
            $said = Get-ServerError $reply
            if ($said) { @{ Error = $said } } else { @{ Error = "The server didn't confirm that it received the report." } }
        } catch {
            $ex = $_.Exception
            while ($ex -and $ex -isnot [Net.WebException] -and $ex.InnerException) { $ex = $ex.InnerException }
            if ($ex -is [Net.WebException] -and $ex.Response) {
                $code = [int]$ex.Response.StatusCode
                $said = Get-ServerError (Read-Reply $ex.Response)
                $ex.Response.Close()
                if ($said) { @{ Error = $said } } else { @{ Error = "The server couldn't take the report (error $code)." } }
            } elseif ($ex -is [Net.WebException]) {
                @{ Error = "Couldn't reach the server. Check your internet connection."; Detail = $ex.Message }
            } else {
                @{ Error = 'Something went wrong while sending the report.'; Detail = $_.Exception.Message }
            }
        }
    })
    [void]$ps.AddArgument($bugReportApi)
    [void]$ps.AddArgument($bytes)
    [void]$ps.AddArgument("BotBar/$version")
    $script:reportSend = @{ Ps = $ps; Handle = $ps.BeginInvoke() }
    $poll = New-Object Windows.Threading.DispatcherTimer
    $poll.Interval = [TimeSpan]::FromMilliseconds(150)
    $poll.Add_Tick({ if ($script:reportSend.Handle.IsCompleted) { $this.Stop(); Complete-ReportSend } })
    $poll.Start()
}

function Complete-ReportSend {
    $j = $script:reportSend
    $script:reportSend = $null
    $result = $null
    try { $result = @($j.Ps.EndInvoke($j.Handle))[0] } catch { $result = @{ Error = 'Something went wrong while sending the report.'; Detail = $_.Exception.Message } }
    finally { $j.Ps.Dispose() }
    if (-not $result) { $result = @{ Error = 'Something went wrong while sending the report.' } }
    $error_ = "$($result.Error)"
    if ($error_) { Write-ErrorLog "Bug report not sent: $error_$(if ($result.Detail) { " ($($result.Detail))" })" }
    else { $script:reportDraft = $null }
    $r = $script:report
    if ($r) { & $r.Done $error_ }
    elseif ($error_) { Show-Message "Your bug report wasn't sent: $error_`n`nOpen Report a bug to try again." 'Warning' }
    else { Show-Message 'Your bug report was sent. Thank you!' }
}

function Get-CleanText([string]$text) {
    ([regex]::Replace("$text", '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]', '') -replace "`r`n", "`n").Trim()
}

# Open the report window, or bring the open one forward.
function Show-ReportWindow {
    if ($script:report) { $w = $script:report.Window; $w.WindowState = 'Normal'; [void]$w.Activate(); return }
    [xml]$x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Report a bug" Width="360" SizeToContent="Height" ResizeMode="NoResize" ShowInTaskbar="False"
        WindowStartupLocation="CenterScreen" Background="#141414" Foreground="#FFFFFF"
        FontFamily="Segoe UI" FontSize="13" UseLayoutRounding="True">
  <Window.Resources>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="#1F1F1F"/>
      <Setter Property="Foreground" Value="#FFFFFF"/>
      <Setter Property="CaretBrush" Value="#FFFFFF"/>
      <Setter Property="SelectionBrush" Value="#4DA3FF"/>
      <Setter Property="BorderBrush" Value="#333333"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="6,5"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TextBox">
            <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="4">
              <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" Focusable="False"
                            HorizontalScrollBarVisibility="Hidden" VerticalScrollBarVisibility="Hidden"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
      <Style.Triggers>
        <Trigger Property="IsKeyboardFocused" Value="True">
          <Setter Property="BorderBrush" Value="#4DA3FF"/>
        </Trigger>
        <Trigger Property="IsReadOnly" Value="True">
          <Setter Property="Foreground" Value="#B8B8B8"/>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style TargetType="Button">
      <Setter Property="FontFamily" Value="Segoe UI Semibold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border Background="{TemplateBinding Background}" CornerRadius="4" Padding="14,5">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <StackPanel Margin="16,10,16,16">
    <TextBlock Text="Send a bug report" FontFamily="Segoe UI Semibold" FontSize="16"/>
    <TextBlock Text="A log is included. A note helps us find the problem." Foreground="#B8B8B8" FontSize="12" Margin="0,2,0,12"/>
    <Grid>
      <TextBox Name="Note" Height="76" TextWrapping="Wrap" AcceptsReturn="True" AcceptsTab="False"/>
      <TextBlock Name="NoteHint" Text="What happened? (optional)" Foreground="#7A7A7A" IsHitTestVisible="False" Margin="9,6,0,0"/>
    </Grid>
    <Grid Margin="0,8,0,0">
      <TextBox Name="Contact"/>
      <TextBlock Name="ContactHint" Text="Email, if you'd like a reply (optional)" Foreground="#7A7A7A" IsHitTestVisible="False" Margin="9,6,0,0"/>
    </Grid>
    <TextBlock Foreground="#7A7A7A" FontSize="11" TextWrapping="Wrap" Margin="0,10,0,0"
               Text="Sends your note, email and a log to nvnx.dev: BotBar and Windows versions, displays, a few settings and recent errors. Your user, profile folder and PC names are hidden."/>
    <TextBlock Name="Status" FontSize="12" TextWrapping="Wrap" Margin="0,10,0,0" Visibility="Collapsed"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,14,0,0">
      <Button Name="Cancel" Content="Cancel" Background="#141414" Foreground="#B8B8B8" Margin="0,0,6,0"/>
      <Button Name="Send" Content="Send report" Background="#2B7FD9" Foreground="#FFFFFF"/>
    </StackPanel>
  </StackPanel>
</Window>
'@
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $x))
    $r = @{ Window = $w }
    foreach ($n in 'Note', 'NoteHint', 'Contact', 'ContactHint', 'Status', 'Cancel', 'Send') { $r[$n] = $w.FindName($n) }
    $r.Colors = @{ Send = '#2B7FD9'; SendLit = '#4DA3FF'; Cancel = '#141414'; CancelLit = '#262626'; Off = '#333333' }
    $script:report = $r

    # Dark title bar in the window's own colour (Windows 11; older versions ignore it)
    $w.Add_SourceInitialized({
        $hwnd = (New-Object Windows.Interop.WindowInteropHelper $this).Handle
        foreach ($a in @(@(20, 1), @(35, 0x141414), @(36, 0xB8B8B8), @(34, 0x333333))) {
            $v = [int]$a[1]
            try { [void][BotBar.Native]::DwmSetWindowAttribute($hwnd, $a[0], [ref]$v, 4) } catch {}
        }
        # No icon at all: a dialog frame with its icons cleared shows none in the title bar.
        # The window stays off the taskbar, which would otherwise show PowerShell's icon.
        try {
            [void][BotBar.Native]::SetWindowLong($hwnd, -20, ([BotBar.Native]::GetWindowLong($hwnd, -20) -bor 0x1))   # WS_EX_DLGMODALFRAME
            foreach ($size in 0, 1) { [void][BotBar.Native]::SendMessage($hwnd, 0x80, [IntPtr]$size, [IntPtr]::Zero) }   # WM_SETICON small, big
            [void][BotBar.Native]::SetWindowPos($hwnd, [IntPtr]::Zero, 0, 0, 0, 0, 0x27)   # NOSIZE|NOMOVE|NOZORDER|FRAMECHANGED
        } catch {}
    })

    $draft = if ($script:reportDraft) { $script:reportDraft } else { @('', '') }
    $r.Note.Text = $draft[0]
    $r.Contact.Text = $draft[1]
    $r.Note.Add_TextChanged({ $script:report.NoteHint.Visibility = if ($this.Text) { 'Collapsed' } else { 'Visible' } })
    $r.Contact.Add_TextChanged({ $script:report.ContactHint.Visibility = if ($this.Text) { 'Collapsed' } else { 'Visible' } })
    if ($r.Note.Text) { $r.NoteHint.Visibility = 'Collapsed' }
    if ($r.Contact.Text) { $r.ContactHint.Visibility = 'Collapsed' }
    # Put each hint exactly where the box draws its first character, so the cursor
    # sits right before the hint's first letter instead of over it.
    $w.Add_ContentRendered({
        $r = $script:report
        foreach ($pair in @(@($r.Note, $r.NoteHint), @($r.Contact, $r.ContactHint))) {
            try {
                $box, $hint = $pair
                $at = $box.GetRectFromCharacterIndex(0)
                if (-not $at.IsEmpty -and $at.Left -ge 0) { $hint.Margin = New-Object Windows.Thickness ($at.Left, $at.Top, 0, 0) }
            } catch {}
        }
    })

    $r.Say = {
        param($text, $color = '#B8B8B8')
        $s = $script:report.Status
        $s.Text = $text
        $s.Foreground = $brushes.ConvertFromString($color)
        $s.Visibility = if ($text) { 'Visible' } else { 'Collapsed' }
    }
    $r.Busy = {
        $b = $script:report.Send
        $b.IsEnabled = $false
        $b.Background = $brushes.ConvertFromString($script:report.Colors.Off)
        $b.Foreground = $brushes.ConvertFromString('#7A7A7A')
        & $script:report.Say "Sending$([char]0x2026)"
    }
    $r.Done = {
        param($problem)
        $c = $script:report
        if (-not $problem) {
            & $c.Say "$([char]0x2713)  Report sent. Thank you!" '#3DDC84'
            $c.Cancel.Content = 'Close'
            $c.Send.Visibility = 'Collapsed'
            $c.Note.IsReadOnly = $true
            $c.Contact.IsReadOnly = $true
            [void]$c.Cancel.Focus()
        } else {
            $c.Send.IsEnabled = $true
            $c.Send.Background = $brushes.ConvertFromString($c.Colors.Send)
            $c.Send.Foreground = $brushes.ConvertFromString('#FFFFFF')
            & $c.Say $problem '#FF8F8F'
        }
    }
    $r.Submit = {
        $c = $script:report
        if ($script:reportSend -or -not $c.Send.IsEnabled -or $c.Send.Visibility -ne 'Visible') { return }
        $note = Get-CleanText $c.Note.Text
        $who  = Get-CleanText $c.Contact.Text
        if ($note.Length -gt $bugMessageMax) { & $c.Say "The note is too long ($($note.Length) of $bugMessageMax characters)." '#FFB020'; return }
        if ($who.Length -gt $bugContactMax) { & $c.Say "The email is too long (limit $bugContactMax characters)." '#FFB020'; return }
        & $c.Busy
        try { $body = New-ReportBody $note (Get-ReportLog) $who }
        catch {
            Write-ErrorLog "Bug report not prepared: $($_.Exception.Message)"
            & $c.Done 'Something went wrong while preparing the report.'
            return
        }
        Start-ReportSend $body
    }

    foreach ($pair in @(@($r.Send, 'Send'), @($r.Cancel, 'Cancel'))) {
        $pair[0].Tag = $pair[1]
        $pair[0].Add_MouseEnter({ if ($this.IsEnabled) { $this.Background = $brushes.ConvertFromString($script:report.Colors["$($this.Tag)Lit"]) } })
        $pair[0].Add_MouseLeave({ if ($this.IsEnabled) { $this.Background = $brushes.ConvertFromString($script:report.Colors[$this.Tag]) } })
    }
    $r.Send.Add_Click({ & $script:report.Submit })
    $r.Cancel.Add_Click({ $script:report.Window.Close() })
    $w.Add_PreviewKeyDown({
        $k = $args[1]
        if ($k.Key -eq 'Escape') { $k.Handled = $true; $this.Close() }
        elseif ($k.Key -eq 'Return' -and (([Windows.Input.Keyboard]::Modifiers -band 'Control') -or $k.OriginalSource -eq $script:report.Contact)) {
            $k.Handled = $true; & $script:report.Submit
        }
    })
    $w.Add_Closed({
        # Closed while sending: keep the text in case it fails
        $c = $script:report
        $script:reportDraft = if ($script:reportSend) { @($c.Note.Text, $c.Contact.Text) } else { $null }
        $script:report = $null
    })

    if ($script:reportSend) { & $r.Busy }   # reopened before an earlier send finished
    $w.Add_ContentRendered({ [void]$script:report.Note.Focus() })
    $w.Show()
    [void]$w.Activate()
}

# --- Right-click menu ---
# Dark like the notch and the report window.
[xml]$menuXaml = @'
<ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" xmlns:bar="clr-namespace:BotBar;assembly=BOTBAR">
  <Style x:Key="Panel" TargetType="Border">
    <Setter Property="Background" Value="#1A1A1A"/>
    <Setter Property="BorderBrush" Value="#383838"/>
    <Setter Property="BorderThickness" Value="1"/>
    <Setter Property="CornerRadius" Value="10"/>
    <Setter Property="Padding" Value="4"/>
  </Style>
  <Style x:Key="Menu" TargetType="ContextMenu">
    <Setter Property="OverridesDefaultStyle" Value="True"/>
    <Setter Property="FontFamily" Value="Segoe UI Variable Text, Segoe UI"/>
    <Setter Property="FontSize" Value="13"/>
    <Setter Property="Foreground" Value="#F2F2F2"/>
    <Setter Property="UseLayoutRounding" Value="True"/>
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="ContextMenu">
          <Border Style="{StaticResource Panel}" MinWidth="236">
            <ItemsPresenter KeyboardNavigation.DirectionalNavigation="Cycle"/>
          </Border>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
  </Style>
  <Style x:Key="Line" TargetType="Separator">
    <Setter Property="OverridesDefaultStyle" Value="True"/>
    <Setter Property="Focusable" Value="False"/>
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="Separator">
          <Border Height="1" Background="#303030" Margin="8,4"/>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
  </Style>
  <Style x:Key="Dial" TargetType="bar:Dial">
    <Setter Property="OverridesDefaultStyle" Value="True"/>
    <Setter Property="Focusable" Value="False"/>
    <Setter Property="Height" Value="24"/>
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="bar:Dial">
          <Grid Background="Transparent">
            <Border Height="4" CornerRadius="2" Background="#4A4A4A"/>
            <Track Name="PART_Track">
              <Track.DecreaseRepeatButton>
                <RepeatButton Focusable="False">
                  <RepeatButton.Template>
                    <ControlTemplate TargetType="RepeatButton"><Border Height="4" CornerRadius="2,0,0,2" Background="#2B7FD9" Margin="0,0,-4,0"/></ControlTemplate>
                  </RepeatButton.Template>
                </RepeatButton>
              </Track.DecreaseRepeatButton>
              <Track.Thumb>
                <Thumb Width="14" Height="14" Focusable="False">
                  <Thumb.Template>
                    <ControlTemplate TargetType="Thumb"><Ellipse Fill="#FFFFFF"/></ControlTemplate>
                  </Thumb.Template>
                </Thumb>
              </Track.Thumb>
            </Track>
          </Grid>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
  </Style>
  <Style x:Key="Row" TargetType="bar:MenuRow">
    <Setter Property="OverridesDefaultStyle" Value="True"/>
    <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
    <Setter Property="Foreground" Value="#F2F2F2"/>
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="bar:MenuRow">
          <Grid Background="Transparent">
            <Border Name="Back" CornerRadius="6" Height="32" Padding="10,0">
              <Grid Name="Content">
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <TextBlock Name="Icon" Text="{TemplateBinding Glyph}" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="14"
                           Foreground="#B8B8B8" Width="26" VerticalAlignment="Center"/>
                <ContentPresenter Grid.Column="1" ContentSource="Header" VerticalAlignment="Center" Margin="0,0,0,2"/>
                <TextBlock Name="Value" Grid.Column="2" Text="{TemplateBinding Value}" Foreground="#8C8C8C" FontSize="12"
                           Margin="24,0,0,2" VerticalAlignment="Center"/>
                <Border Name="Track" Grid.Column="3" Width="32" Height="16" CornerRadius="8" Margin="24,0,0,0" BorderThickness="1"
                        BorderBrush="#7A7A7A" Background="#262626" Visibility="Collapsed">
                  <Ellipse Name="Thumb" Width="8" Height="8" Fill="#B8B8B8" HorizontalAlignment="Left" Margin="3,0"/>
                </Border>
                <Border Name="Field" Grid.Column="3" Width="160" Height="24" CornerRadius="5" Margin="24,0,0,0" Padding="9,0,8,0" BorderThickness="1"
                        BorderBrush="#4A4A4A" Background="#262626" Visibility="Collapsed">
                  <DockPanel>
                    <TextBlock DockPanel.Dock="Right" Text="&#xE70D;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="9"
                               Foreground="#B8B8B8" VerticalAlignment="Center"/>
                    <TextBlock Text="{TemplateBinding Value}" FontSize="12" VerticalAlignment="Center" Margin="0,0,0,1"/>
                  </DockPanel>
                </Border>
                <TextBlock Name="Mark" Grid.Column="3" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="12" Width="12"
                           Margin="24,0,0,0" VerticalAlignment="Center" Foreground="#4DA3FF" Visibility="Collapsed"/>
              </Grid>
            </Border>
            <Popup Name="PART_Popup" Placement="Right" HorizontalOffset="2" VerticalOffset="-5" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade"
                   IsOpen="{Binding IsSubmenuOpen, RelativeSource={RelativeSource TemplatedParent}}">
              <Border Name="List" Style="{StaticResource Panel}" MinWidth="200">
                <ItemsPresenter KeyboardNavigation.DirectionalNavigation="Cycle"/>
              </Border>
            </Popup>
          </Grid>
          <ControlTemplate.Triggers>
            <Trigger Property="Glyph" Value=""><Setter TargetName="Icon" Property="Visibility" Value="Collapsed"/></Trigger>
            <Trigger Property="Value" Value=""><Setter TargetName="Value" Property="Visibility" Value="Collapsed"/></Trigger>
            <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="Back" Property="Background" Value="#2E2E2E"/></Trigger>
            <Trigger Property="IsSubmenuOpen" Value="True"><Setter TargetName="Back" Property="Background" Value="#2E2E2E"/></Trigger>
            <Trigger Property="HasItems" Value="True">
              <Setter TargetName="Mark" Property="Text" Value="&#xE76C;"/>
              <Setter TargetName="Mark" Property="FontSize" Value="10"/>
              <Setter TargetName="Mark" Property="Width" Value="10"/>
              <Setter TargetName="Mark" Property="Margin" Value="10,0,0,0"/>
              <Setter TargetName="Mark" Property="Foreground" Value="#8C8C8C"/>
              <Setter TargetName="Mark" Property="Visibility" Value="Visible"/>
            </Trigger>
            <Trigger Property="Kind" Value="Drop">
              <Setter TargetName="Mark" Property="Visibility" Value="Collapsed"/>
              <Setter TargetName="Value" Property="Visibility" Value="Collapsed"/>
              <Setter TargetName="Field" Property="Visibility" Value="Visible"/>
              <Setter TargetName="PART_Popup" Property="PlacementTarget" Value="{Binding ElementName=Field}"/>
              <Setter TargetName="PART_Popup" Property="Placement" Value="Bottom"/>
              <Setter TargetName="PART_Popup" Property="HorizontalOffset" Value="0"/>
              <Setter TargetName="PART_Popup" Property="VerticalOffset" Value="2"/>
              <Setter TargetName="List" Property="MinWidth" Value="160"/>
            </Trigger>
            <Trigger Property="Kind" Value="Switch"><Setter TargetName="Track" Property="Visibility" Value="Visible"/></Trigger>
            <Trigger Property="Kind" Value="Choice"><Setter TargetName="Mark" Property="Visibility" Value="Hidden"/></Trigger>
            <MultiTrigger>
              <MultiTrigger.Conditions><Condition Property="Kind" Value="Choice"/><Condition Property="IsChecked" Value="True"/></MultiTrigger.Conditions>
              <Setter TargetName="Mark" Property="Text" Value="&#xE73E;"/>
              <Setter TargetName="Mark" Property="Visibility" Value="Visible"/>
            </MultiTrigger>
            <MultiTrigger>
              <MultiTrigger.Conditions><Condition Property="Kind" Value="Switch"/><Condition Property="IsChecked" Value="True"/></MultiTrigger.Conditions>
              <Setter TargetName="Track" Property="Background" Value="#2B7FD9"/>
              <Setter TargetName="Track" Property="BorderBrush" Value="#2B7FD9"/>
              <Setter TargetName="Thumb" Property="Fill" Value="#FFFFFF"/>
              <Setter TargetName="Thumb" Property="HorizontalAlignment" Value="Right"/>
            </MultiTrigger>
            <Trigger Property="Kind" Value="Accent"><Setter Property="Foreground" Value="#4DA3FF"/><Setter TargetName="Icon" Property="Foreground" Value="#4DA3FF"/></Trigger>
            <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Content" Property="Opacity" Value="0.4"/></Trigger>
            <Trigger Property="Kind" Value="Label">
              <Setter Property="Foreground" Value="#8C8C8C"/>
              <Setter Property="FontSize" Value="11"/>
              <Setter TargetName="Back" Property="Height" Value="24"/>
              <Setter TargetName="Content" Property="Opacity" Value="1"/>
            </Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
  </Style>
</ResourceDictionary>
'@.Replace('assembly=BOTBAR', "assembly=$([BotBar.Skin].Assembly.GetName().Name)")
$menuStyles = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $menuXaml))
$menu.Style = $menuStyles['Menu']

# Icons from the font that comes with Windows
$glyphs = @{ Update = 0xE896; Seen = 0xE7B3; Layout = 0xE8A9; Behavior = 0xE9E9; Agents = 0xE756; Startup = 0xE7E8; Updates = 0xE895; Bug = 0xEBE8; Exit = 0xE711 }

function Add-MenuItem($parent, $header, $action, $icon, $kind = '', $checked, $value = '') {
    $item = New-Object BotBar.MenuRow
    $item.Style = $menuStyles['Row']
    $item.Header = $header
    $item.Kind = $kind
    $item.Value = $value
    if ($icon) { $item.Glyph = "$([char]$glyphs[$icon])" }
    $item.IsChecked = [bool]$checked
    if ($kind -eq 'Label') { $item.IsEnabled = $false }
    if ($action) { $item.Add_Click($action) }
    [void]$parent.Items.Add($item)
    $item
}

function Add-MenuLine($parent) {
    $line = New-Object Windows.Controls.Separator
    $line.Style = $menuStyles['Line']
    [void]$parent.Items.Add($line)
}

# A switch for one on/off setting. The menu stays open, to change more than one. -Opposite is for a
# switch that is on while its setting is off.
function Add-Toggle($parent, $header, $key, [switch]$Opposite) {
    $item = Add-MenuItem $parent $header -kind Switch -checked ([bool]$settings[$key] -ne [bool]$Opposite) -action {
        $settings[$this.Tag] = -not $settings[$this.Tag]
        $this.IsChecked = -not $this.IsChecked
        Save-Settings
        $script:lastSignature = $null
        Update-Bar
    }
    $item.Tag = $key
    $item.StaysOpenOnClick = $true
}

# A field with a list of choices that drops down from it. $choices has a label for every value. The
# menu stays open, and only the list closes.
function Add-Drop($parent, $header, $key, $choices) {
    $drop = Add-MenuItem $parent $header -kind Drop -value $choices[[object]$settings[$key]]
    $drop.Tag = $key
    foreach ($c in $choices.GetEnumerator()) {
        $item = Add-MenuItem $drop $c.Value -kind Choice -checked ($settings[$key] -eq $c.Key) -action {
            $list = $this.Parent
            foreach ($i in $list.Items) { $i.IsChecked = $i -eq $this }
            $list.Value = $this.Header
            $list.IsSubmenuOpen = $false
            $settings[$list.Tag] = $this.Tag
            Save-Settings
            if ($list.Tag -eq 'BarLook') { Move-Notch }
        }
        $item.Tag = $c.Key
        $item.StaysOpenOnClick = $true
    }
}

# The volume: a slider with its value beside it. It works only while $switch, the row of the switch
# for the sounds, is on.
function Add-Volume($parent, $switch) {
    $dial = New-Object BotBar.Dial
    $dial.Style = $menuStyles['Dial']
    $dial.Width = 120; $dial.Maximum = 100; $dial.Value = $settings.Volume
    $dial.Margin = '20,0,0,0'
    $number = New-Object Windows.Controls.TextBlock
    $number.Width = 38; $number.TextAlignment = 'Right'; $number.VerticalAlignment = 'Center'
    $number.Text = "$($dial.Value)%"
    $dial.Tag = $number
    $label = New-Object Windows.Controls.TextBlock
    $label.Text = 'Volume'; $label.VerticalAlignment = 'Center'
    $line = New-Object Windows.Controls.DockPanel
    foreach ($c in $number, $dial) { [Windows.Controls.DockPanel]::SetDock($c, 'Right'); [void]$line.Children.Add($c) }
    [void]$line.Children.Add($label)
    $dial.Add_ValueChanged({
        $this.Tag.Text = "$($this.Value)%"
        $settings.Volume = [int]$this.Value
        $volumeSet.Stop(); $volumeSet.Start()
    })
    $item = Add-MenuItem $parent $line
    $item.Slider = $dial
    $item.StaysOpenOnClick = $true
    [void]$item.SetBinding([Windows.UIElement]::IsEnabledProperty, (New-Object Windows.Data.Binding 'IsChecked' -Property @{ Source = $switch }))
}

# Once the slider rests: save the volume and let it be heard.
$volumeSet = New-Object Windows.Threading.DispatcherTimer
$volumeSet.Interval = [TimeSpan]::FromMilliseconds(250)
$volumeSet.Add_Tick({ $volumeSet.Stop(); $preview.Stop(); Save-Settings; Update-Sounds; Play-Sound 'done' })

$preview = New-Object Windows.Threading.DispatcherTimer
$preview.Interval = [TimeSpan]::FromMilliseconds(1500)
$preview.Add_Tick({ $preview.Stop(); try { $players.waiting.Play() } catch {} })

function Build-Menu {
    $menu.Items.Clear()

    if ($script:update -and -not $script:installing) {
        $label = if ($exeInstall) { "Update to BotBar $($script:update.Version)" } else { "Download BotBar $($script:update.Version)" }
        [void](Add-MenuItem $menu $label { Install-Update } -icon Update -kind Accent)
    }
    if ($script:unseen) {
        [void](Add-MenuItem $menu 'Mark all as seen' -icon Seen -action {
            foreach ($i in $script:info.Values) { $i.Unseen = $false }
            $script:lastSignature = $null
            Update-Bar
        })
    }
    if ($menu.Items.Count) { Add-MenuLine $menu }

    $layout = Add-MenuItem $menu 'Layout' -icon Layout
    $snap = Add-MenuItem $layout 'Snap to sides and corners' -kind Switch -checked $settings.Snap -action {
        $settings.Snap = -not $settings.Snap
        # Unticked, the notch belongs at the top: bring it back from a side or corner.
        if (-not $settings.Snap -and $script:edge -ne 'Top') {
            $settings.Offset = if ($script:edge -like '*Left') { 0 } else { 1 }
            $settings.Position = 'Custom'
            $settings.Edge = 'Top'
            Move-Notch
        }
        Save-Settings
    }
    $snap.IsEnabled = -not $settings.Taskbar
    [void](Add-MenuItem $layout 'Keep in the taskbar' -kind Switch -checked $settings.Taskbar -action {
        $settings.Taskbar = -not $settings.Taskbar
        Save-Settings
        Move-Notch   # unticked, back to where it was
    })
    Add-Drop $layout 'Taskbar shape' 'BarLook' ([ordered]@{ Corner = 'Tucked in the corner'; Line = 'Along the bottom'; Pill = 'Floating pill' })
    $layout.Items[$layout.Items.Count - 1].IsEnabled = [bool]$settings.Taskbar
    Add-Toggle $layout 'Lock position' 'Locked'
    Add-MenuLine $layout
    [void](Add-MenuItem $layout 'Session list' -kind Label)
    Add-Toggle $layout 'Show completed sessions' 'ShowDone'
    Add-Toggle $layout 'Compact' 'TwoLine' -Opposite   # one line a row instead of two

    $behavior = Add-MenuItem $menu 'Behavior' -icon Behavior
    [void](Add-MenuItem $behavior 'Session list' -kind Label)
    Add-Toggle $behavior 'Open on click, not hover' 'ClickOpen'
    Add-Toggle $behavior 'Open on alerts' 'AlertOpen'
    Add-MenuLine $behavior
    [void](Add-MenuItem $behavior 'When idle' -kind Label)
    Add-Toggle $behavior 'Shrink and dim' 'FadeIdle'
    $times = [ordered]@{}
    # A time set by hand in the settings file is in the list too.
    foreach ($m in @(0..10) + $settings.HideAfterMinutes | Sort-Object -Unique) {
        $times[[object]$m] = if ($m -eq 1) { 'After 1 minute' } elseif ($m) { "After $m minutes" } else { 'Never' }
    }
    Add-Drop $behavior 'Slide away' 'HideAfterMinutes' $times
    Add-MenuLine $behavior
    [void](Add-MenuItem $behavior 'Fullscreen apps' -kind Label)
    Add-Toggle $behavior 'Hide under them' 'HideFullscreen'
    Add-MenuLine $behavior
    [void](Add-MenuItem $behavior 'Sounds' -kind Label)
    Add-Toggle $behavior 'Play a sound on alerts' 'Sound'
    Add-Volume $behavior $behavior.Items[$behavior.Items.Count - 1]
    $try = Add-MenuItem $behavior 'Preview sounds' { try { $players.done.Play() } catch {}; $preview.Start() }
    $try.StaysOpenOnClick = $true

    $codex = (Test-Path $codexHome) -or (Test-CodexHooks)
    $wsl = Test-WslInstalled
    $agents = Add-MenuItem $menu 'Agents' -icon Agents
    Add-Toggle $agents 'Track Claude Code sessions' 'Claude'
    if ($codex) {
        [void](Add-MenuItem $agents 'Track Codex sessions' -kind Switch -checked (Test-CodexHooks) -action {
            try {
                if (Test-CodexHooks) { Uninstall-CodexHooks }
                else {
                    Install-CodexHooks
                    [void][Windows.MessageBox]::Show(
                        "BotBar added its hooks to $codexHooksFile.`n`n$codexTrust",
                        'BotBar', 'OK', 'Information')
                }
            } catch {
                Write-ErrorLog "Codex hooks not changed: $($_.Exception.Message)"
                [void][Windows.MessageBox]::Show("Couldn't update $codexHooksFile`n`n$($_.Exception.Message)", 'BotBar', 'OK', 'Warning')
            }
            $script:lastSignature = $null
            Update-Bar
        })
    }
    if ($wsl) { Add-Toggle $agents 'Track WSL sessions' 'Wsl' }
    Add-MenuLine $menu

    [void](Add-MenuItem $menu 'Start with Windows' -icon Startup -kind Switch -checked (Test-Path $startupLink) -action {
        if (Test-Path $startupLink) { Remove-Item $startupLink }
        else {
            $link = (New-Object -ComObject WScript.Shell).CreateShortcut($startupLink)
            # The portable copy starts through its exe, so it still knows it's portable after a restart.
            if ($portable) { $link.TargetPath = $portableExe }
            else {
                $link.TargetPath = "$env:windir\System32\wscript.exe"
                $link.Arguments = '"{0}"' -f (Join-Path $PSScriptRoot 'BotBar.vbs')
            }
            $link.Save()
        }
    })
    $updates = Add-MenuItem $menu 'Updates' -icon Updates -value $version
    [void](Add-MenuItem $updates 'Check for updates now' { Start-UpdateCheck -Asked })
    Add-MenuLine $updates
    $modes = [ordered]@{ Auto = 'Install automatically'; Notify = 'Tell me when one is out'; Off = "Don't check" }
    foreach ($m in $modes.Keys) {
        $item = Add-MenuItem $updates $modes[$m] -kind Choice -checked ($settings.UpdateMode -eq $m) -action { $settings.UpdateMode = $this.Tag; Save-Settings }
        $item.Tag = $m
        # Only the exe versions can replace themselves; a cloned or unzipped copy is updated by hand.
        if ($m -eq 'Auto' -and -not $exeInstall) { $item.IsEnabled = $false; $item.Header = "$($modes[$m]) (exe versions only)" }
    }
    Add-MenuLine $updates
    [void](Add-MenuItem $updates "BotBar $version$(if ($portable) { ' (portable)' })" -kind Label)
    [void](Add-MenuItem $menu 'Report a bug' { Show-ReportWindow } -icon Bug)
    Add-MenuLine $menu
    [void](Add-MenuItem $menu 'Exit BotBar' { $window.Close() } -icon Exit)
}

# Activating the window lets the menu notice clicks elsewhere and close itself.
$menu.Add_Opened({ Build-Menu; [void]$window.Activate() })

# Expand while the cursor is over the notch. Polled rather than MouseEnter/Leave, which
# fire spuriously while the notch resizes under the cursor and make it flicker.
$hover = New-Object Windows.Threading.DispatcherTimer
$hover.Interval = [TimeSpan]::FromMilliseconds(40)
$script:outside = 0
$hover.Add_Tick({
    if ($menu.IsOpen -or $script:dragging) { return }
    Update-OverTaskbar
    $c = [System.Windows.Forms.Cursor]::Position
    $p = $slot.PointFromScreen((New-Object Windows.Point $c.X, $c.Y))
    # A little slack around the notch so the small idle version is still easy to hit, but none past
    # the edge of the screen it is on, where the next one may be.
    $slack = 12
    # Closed in the taskbar, only the taskbar itself counts and not what is just above it.
    $above = if ($script:edge -eq 'BottomBarLeft' -and -not $detailsBox.Tag) { [math]::Max(0.0, [math]::Min([double]$slack, $script:gap.Bar - $script:gap.Y - $slot.ActualHeight)) } else { $slack }
    $over = -not $script:hidden -and -not $pill.InCut($p, $slack) -and
            $p.X -ge $(if ($script:edge -like '*Left') { -$script:gap.X } else { -$slack }) -and
            $p.Y -ge $(if ($script:edge -like 'Top*') { 0 } else { -$above }) -and
            $p.X -lt $slot.ActualWidth + $(if ($script:edge -like '*Right') { 0 } else { $slack }) -and
            $p.Y -lt $slot.ActualHeight + $(if ($script:edge -like 'Bottom*') { $script:gap.Y } else { $slack })
    # Slipping off for a moment doesn't close it.
    $script:outside = if ($over) { 0 } else { $script:outside + 1 }
    if (-not $over -and $script:outside -lt 4) { return }
    # When it takes a click to open, hovering only brings the notch back if it has slid away.
    $open = $over -and (-not $settings.ClickOpen -or $detailsBox.Tag)
    if ($over -eq $script:near -and $open -eq [bool]$detailsBox.Tag) { return }
    $script:near = $over
    Set-Open $details $open
    Update-Look
})
$window.Add_ContentRendered({
    Set-Position; Initialize-Dragging; $hover.Start()
    if ($script:hooksReplaced) {
        $script:hooksReplaced = $false
        Show-Message "BotBar replaced its Codex hooks with safer ones, so Codex sessions stop showing until you trust them again.`n`n$codexTrust"
    }
})

# Tool window: stays out of Alt-Tab.
$window.Add_SourceInitialized({
    $hwnd = (New-Object Windows.Interop.WindowInteropHelper $window).Handle
    $style = [BotBar.Native]::GetWindowLong($hwnd, -20)
    [void][BotBar.Native]::SetWindowLong($hwnd, -20, $style -bor 0x80)
    Set-Position
})

$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromSeconds(1)
$timer.Add_Tick({ Receive-TabFocus; Receive-WslPoll; Start-WslPoll; Update-Bar; Update-Screen; Update-Look; Update-Updates; if (-not $menu.IsOpen) { $window.Topmost = $true } })
$timer.Start()

# Anything that would otherwise go unseen is written to the error log first.
$window.Dispatcher.Add_UnhandledException({ Write-ErrorLog "Unexpected error: $($args[1].Exception)" })

Update-Bar
Update-Look
[void]$window.ShowDialog()
$timer.Stop()
$hover.Stop()
$mutex.ReleaseMutex()
if ($script:restartWith) {
    if ($script:restartArgs) { Start-Process $script:restartWith -ArgumentList $script:restartArgs }
    else { Start-Process $script:restartWith }
}
