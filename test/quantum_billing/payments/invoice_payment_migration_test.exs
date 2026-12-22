defmodule QuantumBilling.Payments.InvoicePaymentMigrationTest do
  use QuantumBilling.DataCase, async: false

  alias QuantumBilling.Payments.InvoicePayment
  alias QuantumBilling.Release

  test "migration and legacy backup restore infer the same historical settlements" do
    # Use a separate, sandboxed schema so the test never drops the live ledger.
    schema = "biz_payment_test_#{System.unique_integer([:positive])}"
    Repo.query!("CREATE SCHEMA #{schema}")

    Repo.query!("""
    CREATE TABLE #{schema}.invoices (
      id bigint PRIMARY KEY, status text, currency text, grand_total bigint,
      settled_amount bigint, razorpay_payment_id text
    )
    """)

    Repo.query!("""
    INSERT INTO #{schema}.invoices VALUES
      (1, 'Paid', 'INR', 1000, 900, 'pay_abc'),
      (2, 'Paid', 'INR', 2000, NULL, 'pay_abc'),
      (3, 'Paid', 'USD', 3000, NULL, 'ext:bank'),
      (4, 'Paid', NULL, 4000, NULL, NULL),
      (5, 'Sent', 'INR', 5000, NULL, NULL)
    """)

    migration = QuantumBilling.Repo.TenantMigrations.CreateInvoicePayments

    unless Code.ensure_loaded?(migration) do
      Code.require_file(
        "20261210041026_create_invoice_payments.exs",
        Release.tenant_migrations_path()
      )
    end

    assert :ok =
             Ecto.Migrator.up(Repo, 20_261_210_041_026, migration,
               prefix: schema,
               migration_lock: false,
               log: false
             )

    Repo.with_business(%{schema: schema}, fn ->
      expected = [
        {1, 900, "INR", "pay_abc", nil, true},
        {2, 2000, "INR", nil, "pay_abc", true},
        {3, 3000, "USD", nil, "ext:bank", true},
        {4, 4000, "INR", nil, nil, true}
      ]

      assert settlements() == expected
      assert {4, _} = Repo.delete_all(InvoicePayment)
      assert InvoicePayment.backfill_from_paid_invoices() == 4
      assert settlements() == expected
    end)
  end

  defp settlements do
    Repo.all(
      from p in InvoicePayment,
        order_by: p.invoice_id,
        select:
          {p.invoice_id, p.amount, p.currency, p.provider_payment_id, p.reference, p.inferred}
    )
  end
end
