using System;

namespace LabStudio;

internal static class ViewportScale
{
    internal static double ForSize(double width, double height, double scrollbarWidth) =>
        Math.Clamp(Math.Min((width - scrollbarWidth) / 1280.0, height / 900.0), 1.0, 2.0);
}
