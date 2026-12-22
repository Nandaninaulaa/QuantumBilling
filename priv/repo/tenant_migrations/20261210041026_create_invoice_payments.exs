defmodule QuantumBilling.Repo.TenantMigrations.CreateInvoicePayments do
  use Ecto.Migration

  def up do
    create table(:invoice_payments) do
      add :invoice_id, references(:invoices, on_delete: :delete_all), null: false
      add :amount, :bigint, null: false
      add :currency, :string, size: 3, null: false
      add :paid_on, :date
      add :method, :string
      add :reference, :text
      add :provider_payment_id, :string
      add :note, :text
      add :actor_id, :bigint
      add :inferred, :boolean, default: false, null: false
      timestamps(type: :utc_datetime)
    end

    create index(:invoice_payments, [:invoice_id])

    create unique_index(:invoice_payments, [:provider_payment_id],
             where: "provider_payment_id IS NOT NULL"
           )

    create constraint(:invoice_payments, :invoice_payments_nonnegative_amount,
             check: "amount >= 0"
           )

    create constraint(:invoice_payments, :invoice_payments_valid_method,
             check:
               "CASE WHEN method IS NULL THEN inferred ELSE method IN ('razorpay', 'bank_transfer', 'upi', 'cash', 'cheque', 'tds', 'other') END"
           )

    # Preserve every old reference, but reserve each historical gateway ID once.
    # The oldest invoice wins if old data reused an ID across invoices.
    execute("""
    WITH paid AS (
      SELECT *, left(razorpay_payment_id, 4) = 'pay_' AND
        row_number() OVER (PARTITION BY razorpay_payment_id ORDER BY id) = 1 AS gateway_id
      FROM "#{prefix()}".invoices
      WHERE status = 'Paid'
    )
    INSERT INTO "#{prefix()}".invoice_payments
      (invoice_id, amount, currency, reference, provider_payment_id, inferred, inserted_at, updated_at)
    SELECT id, COALESCE(settled_amount, grand_total, 0), COALESCE(currency, 'INR'),
      CASE WHEN gateway_id THEN NULL ELSE razorpay_payment_id END,
      CASE WHEN gateway_id THEN razorpay_payment_id END,
      TRUE, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
    FROM paid
    """)
  end

  def down do
    drop table(:invoice_payments)
  end
end
