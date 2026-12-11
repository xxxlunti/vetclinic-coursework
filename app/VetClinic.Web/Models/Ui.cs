namespace VetClinic.Web.Models;

public static class Ui
{
    public static string StatusBadge(string s) => s switch
    {
        "заплановано" => "bg-primary",
        "триває"      => "bg-warning text-dark",
        "завершено"   => "bg-success",
        "скасовано"   => "bg-secondary",
        "неявка"      => "bg-danger",
        _             => "bg-light text-dark"
    };

    public static string SpeciesIcon(string? s)
    {
        var t = (s ?? "").ToLowerInvariant();
        if (t.StartsWith("соба")) return "🐶";
        if (t.StartsWith("кіт") || t.StartsWith("кіш")) return "🐱";
        if (t.StartsWith("крол") || t.StartsWith("кріл")) return "🐰";
        if (t.StartsWith("птах") || t.StartsWith("папуг")) return "🦜";
        if (t.StartsWith("гризун") || t.StartsWith("хом") || t.StartsWith("морськ")) return "🐹";
        if (t.StartsWith("репт") || t.StartsWith("плаз") || t.StartsWith("череп")) return "🐢";
        return "🐾";
    }

    public static string Money(decimal v) => v.ToString("N2", System.Globalization.CultureInfo.GetCultureInfo("uk-UA")) + " ₴";
}
