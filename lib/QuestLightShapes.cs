// The room light's black shapes on white: the page (Show-QuestRoomLight.ps1) and the lock screen's picture
// (Set-QuestLockPicture.ps1). The screen may face the headset: large irregular shapes give its cameras corners to
// track, which plain white does not. Mostly white, for the light; the same shapes every time (fixed seed).
// No "using" lines, since the page's script appends this to its own C#. C# 5, for Windows PowerShell 5.1.
public static class QuestLightShapes {
    // clearClock: none at the top centre, where the lock screen has its clock.
    public static void Draw(System.Drawing.Graphics g, int width, int height, bool clearClock) {
        var rnd = new System.Random(7);
        const int cols = 7, rows = 4;
        float w = width / (float)cols, h = height / (float)rows, r = System.Math.Min(w, h) * 0.42f;
        for (int y = 0; y < rows; y++) for (int x = 0; x < cols; x++) {
            int n = rnd.Next(3, 7);
            double turn = rnd.NextDouble() * System.Math.PI * 2, size = 0.6 + rnd.NextDouble() * 0.4;
            float cx = (x + 0.4f + (float)rnd.NextDouble() * 0.2f) * w, cy = (y + 0.4f + (float)rnd.NextDouble() * 0.2f) * h;
            var pts = new System.Drawing.PointF[n];
            for (int i = 0; i < n; i++) {
                double a = turn + (i + rnd.NextDouble() * 0.5) * System.Math.PI * 2 / n, d = r * size * (0.6 + rnd.NextDouble() * 0.4);
                pts[i] = new System.Drawing.PointF(cx + (float)(System.Math.Cos(a) * d), cy + (float)(System.Math.Sin(a) * d));
            }
            // Skipped only here, so that the others stay where they are on the page.
            if (clearClock && y == 0 && x >= 2 && x <= 4) continue;
            g.FillPolygon(System.Drawing.Brushes.Black, pts);
        }
    }
}
