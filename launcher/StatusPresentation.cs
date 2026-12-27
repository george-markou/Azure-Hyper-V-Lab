#nullable enable
using System;

namespace LabStudio;

internal static class StatusPresentation
{
    internal static string? Alert(string status, string message)
    {
        bool terminal = status is "completed" or "failed" or "cancelled";
        if (!terminal && (message.Contains("Last error:", StringComparison.OrdinalIgnoreCase) ||
                          message.Contains("Last result:", StringComparison.OrdinalIgnoreCase)) &&
            message.Contains("credential", StringComparison.OrdinalIgnoreCase) &&
            message.Contains("invalid", StringComparison.OrdinalIgnoreCase))
            return "Guest sign-in has not succeeded. Windows may still be starting, or the lab password may be incorrect. Setup is retrying.";

        if (!terminal && message.Contains("waiting for Windows setup or sign-in", StringComparison.OrdinalIgnoreCase) &&
            message.Contains("script will keep trying", StringComparison.OrdinalIgnoreCase))
            return "Guest setup is taking longer than expected. It may be waiting for input, or the lab password may be incorrect. Setup is retrying.";

        if (status is "failed" or "cancelled")
            return message.Replace(" Check the guest console for setup prompts and verify the local Administrator password.",
                " Guest setup may need input, or the lab password may be incorrect. The launcher cannot resolve guest setup prompts yet.",
                StringComparison.OrdinalIgnoreCase);

        string trimmed = message.TrimStart();
        return trimmed.StartsWith("WARNING:", StringComparison.OrdinalIgnoreCase) ||
               trimmed.StartsWith("ERROR:", StringComparison.OrdinalIgnoreCase) ? message : null;
    }
}
