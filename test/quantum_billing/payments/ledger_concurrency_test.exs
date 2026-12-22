defmodule QuantumBilling.Payments.LedgerConcurrencyTest do
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias QuantumBilling.AccountsFixtures
  alias QuantumBilling.Businesses
  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Payments
  alias QuantumBilling.Payments.InvoicePayment
  alias QuantumBilling.Repo

  test "simultaneous deliveries of the same gateway payment create one ledger entry" do
    {business, owner} =
      Sandbox.unboxed_run(Repo, fn ->
        owner = AccountsFixtures.unconfirmed_user_fixture()
        {:ok, business} = Businesses.create(owner, %{"name" => "Ledger concurrency"})
        {business, owner}
      end)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.query!(~s(DROP SCHEMA "#{business.schema}" CASCADE))
        Repo.delete!(business)
        Repo.delete!(owner)
      end)
    end)

    invoice =
      in_business(business, fn ->
        Repo.insert!(%Invoice{
          invoice_number: "INV-0001",
          status: "Sent",
          invoice_date: ~D[2026-11-12],
          client_name: "Example Buyer",
          place_of_supply: "Maharashtra (27)",
          taxable_value: 10_000,
          grand_total: 10_000
        })
      end)

    event = %{
      "event" => "payment.captured",
      "payload" => %{
        "payment" => %{
          "entity" => %{
            "id" => "pay_concurrent",
            "amount" => 10_000,
            "currency" => "INR",
            "notes" => %{"invoice_number" => invoice.invoice_number}
          }
        }
      }
    }

    test = self()

    tasks =
      Enum.map(1..2, fn _ ->
        Task.async(fn ->
          in_business(business, fn ->
            send(test, {:ready, self()})

            receive do
              :settle -> Payments.process_razorpay_webhook(event)
            end
          end)
        end)
      end)

    Enum.each(tasks, fn %{pid: pid} ->
      assert_receive {:ready, ^pid}, 5_000
    end)

    Enum.each(tasks, &send(&1.pid, :settle))

    assert [first, second] = Task.await_many(tasks)
    assert {:ok, %{status: "Paid"}} = first
    assert {:ok, %{status: "Paid"}} = second

    in_business(business, fn ->
      assert [%InvoicePayment{amount: 10_000, provider_payment_id: "pay_concurrent"}] =
               Repo.all(InvoicePayment)
    end)
  end

  defp in_business(business, callback) do
    Sandbox.unboxed_run(Repo, fn -> Repo.with_business(business, callback) end)
  end
end
