defmodule QuantumBilling.Payments.InvoicePayment do
  @moduledoc "A tenant-local record of the principal applied to an invoice."

  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query, only: [from: 2]

  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Repo

  @methods ~w(razorpay bank_transfer upi cash cheque tds other)

  schema "invoice_payments" do
    belongs_to :invoice, Invoice
    field :amount, :integer
    field :currency, :string
    field :paid_on, :date
    field :method, :string
    field :reference, :string
    field :provider_payment_id, :string
    field :note, :string
    field :actor_id, :integer
    field :inferred, :boolean, default: false
    timestamps(type: :utc_datetime)
  end

  def methods, do: @methods

  @doc "Methods a payment recorded by hand or through the API may carry. Razorpay payments arrive by webhook."
  def offline_methods, do: @methods -- ["razorpay"]

  def insert_settlement(%Invoice{} = invoice, attrs) do
    %__MODULE__{
      invoice_id: invoice.id,
      amount: invoice.settled_amount,
      currency: invoice.currency || "INR"
    }
    |> change(attrs)
    |> validate_required(:method)
    |> validate_inclusion(:method, @methods)
    |> check_constraint(:method, name: :invoice_payments_valid_method)
    |> unique_constraint(:provider_payment_id)
    |> Repo.insert()
  end

  @doc false
  def backfill_from_paid_invoices do
    now = DateTime.utc_now(:second)

    paid =
      from invoice in Invoice,
        where: invoice.status == "Paid",
        select: %{
          invoice_id: invoice.id,
          amount: coalesce(invoice.settled_amount, coalesce(invoice.grand_total, 0)),
          currency: coalesce(invoice.currency, "INR"),
          reference:
            fragment(
              "CASE WHEN left(?, 4) = 'pay_' AND row_number() OVER (PARTITION BY ? ORDER BY ?) = 1 THEN NULL ELSE ? END",
              invoice.razorpay_payment_id,
              invoice.razorpay_payment_id,
              invoice.id,
              invoice.razorpay_payment_id
            ),
          provider_payment_id:
            fragment(
              "CASE WHEN left(?, 4) = 'pay_' AND row_number() OVER (PARTITION BY ? ORDER BY ?) = 1 THEN ? END",
              invoice.razorpay_payment_id,
              invoice.razorpay_payment_id,
              invoice.id,
              invoice.razorpay_payment_id
            ),
          inferred: true,
          inserted_at: ^now,
          updated_at: ^now
        }

    {count, _} = Repo.insert_all(__MODULE__, paid)
    count
  end
end
