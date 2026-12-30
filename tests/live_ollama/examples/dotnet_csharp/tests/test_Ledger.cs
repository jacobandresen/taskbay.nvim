namespace App;

public static class LedgerTests
{
    public static void Run()
    {
        if (Ledger.Total(new[] { 10, 20, -5 }) != 25)
            throw new Exception("Total failed");
    }
}
