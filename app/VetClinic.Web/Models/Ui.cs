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

    public static string Money(decimal v) => v.ToString("N2", System.Globalization.CultureInfo.GetCultureInfo("uk-UA")) + " ₴";
}
