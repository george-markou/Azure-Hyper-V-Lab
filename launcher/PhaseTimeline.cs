using System;

namespace LabStudio;

public sealed record PhaseItem(string Label, string Detail, string Kind, string Symbol);

internal static class PhaseTimeline
{
    internal static int CompletedCount(int total, string scenario, string status, int percent, int? reportedIndex)
    {
        if (status == "completed") return total;
        int completed = reportedIndex ?? -1;
        if (reportedIndex is null && scenario != "arc" && percent >= 0)
        {
            for (int i = 0; i <= total; i++)
                if ((int)Math.Floor(100.0 * i / total) == percent) { completed = i; break; }
        }
        return completed;
    }

    internal static PhaseItem[] Build(string[] labels, string scenario, string status, int percent, int? reportedIndex)
    {
        int completed = CompletedCount(labels.Length, scenario, status, percent, reportedIndex);
        bool finalizing = completed == labels.Length && status != "completed";
        if (finalizing) completed--;

        var result = new PhaseItem[labels.Length];
        for (int i = 0; i < labels.Length; i++)
        {
            string kind = i < completed ? "done" : i == completed ?
                status == "failed" ? "failed" : status == "cancelled" ? "cancelled" : "active" : "pending";
            string detail = kind switch
            {
                "done" => "Completed",
                "failed" => finalizing ? "Completion not confirmed" : "Setup stopped here",
                "cancelled" => "Cancelled",
                "active" => status == "stopping" ? "Stop requested" : status == "waiting" ? "Waiting for confirmation" :
                    finalizing ? "Finishing up" : "In progress",
                _ => completed < 0 ? "Awaiting progress" : "Pending"
            };
            string symbol = kind switch { "done" => "✓", "failed" => "!", "cancelled" => "–", _ => (i + 1).ToString() };
            result[i] = new PhaseItem(labels[i], detail, kind, symbol);
        }
        return result;
    }
}
