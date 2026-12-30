namespace App;

/// <summary>Simple integer ledger helpers.</summary>
public static class Ledger
{
    public static int Total(IEnumerable<int> amounts) => amounts.Sum();
}
