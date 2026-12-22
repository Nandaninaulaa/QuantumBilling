defmodule QuantumBilling.Invoices.Export do
  @moduledoc """
  Exports, and the rupees the GST returns and the e-invoice report them in.

  One rule for GSTR-1 (Table 6A) and the IRP e-invoice, so the two never
  disagree about an invoice. An export is marked by the API's `export_type`
  or the form's "Export Invoice" type, and its buyer has no GSTIN: a buyer
  with one is in India (an SEZ unit, say), so its invoice stays B2B.

  Amounts are stored in the invoice's currency. `in_rupees/2` and
  `lines_in_rupees/3` convert them at its exchange rate; `rate_problem/1` says
  when that rate can't be trusted to.
  """

  alias QuantumBilling.EInvoice.Payload
  alias QuantumBilling.Invoices.Invoice

  @types ["EXPORT_WITH_PAY", "EXPORT_WITHOUT_PAY"]

  @doc "The `export_type` values that mark an export."
  def types, do: @types

  @doc "Whether `invoice` is a supply to a buyer outside India."
  def export?(%Invoice{} = invoice) do
    (invoice.export_type in @types or invoice.invoice_type == "Export Invoice") and
      blank?(invoice.client_gstin)
  end

  @doc """
  `:wpay` when IGST is paid on the export, `:wopay` under a LUT or bond. The
  API says which; the form's "Export Invoice" does not, so its tax decides.
  """
  def kind(%Invoice{export_type: "EXPORT_WITH_PAY"}), do: :wpay
  def kind(%Invoice{export_type: "EXPORT_WITHOUT_PAY"}), do: :wopay
  def kind(%Invoice{} = invoice), do: if(head(invoice, :igst) > 0, do: :wpay, else: :wopay)

  @doc """
  Why an export's tax can't be reported as it stands, as phrases that follow
  the document's name ("charges CGST/SGST, ..."). Empty when it can.
  """
  def tax_problems(%Invoice{} = invoice) do
    [
      if(head(invoice, :cgst) + head(invoice, :sgst) != 0,
        do: "charges CGST/SGST, but an export carries IGST alone"
      ),
      if(kind(invoice) == :wopay and head(invoice, :igst) != 0,
        do: "is marked as an export without payment of tax (LUT or bond), but charges IGST"
      ),
      if(kind(invoice) == :wpay and untaxed?(invoice),
        do: "is marked as an export with payment of tax, but charges no IGST"
      )
    ]
    |> Enum.reject(&is_nil/1)
  end

  @doc """
  Why a foreign-currency invoice can't be converted to rupees, as a phrase
  like `tax_problems/1`'s, or `nil`. 1 is the column's default: a rate for a
  foreign currency nobody set.
  """
  def rate_problem(%Invoice{currency: currency}) when currency in [nil, "INR"], do: nil

  def rate_problem(%Invoice{currency: currency} = invoice) do
    rate = rate(invoice)

    cond do
      is_nil(rate) or Decimal.compare(rate, 0) != :gt -> "has no exchange rate for #{currency}"
      Decimal.equal?(rate, 1) -> "has #{currency} at the default exchange rate of 1"
      true -> nil
    end
  end

  @doc "Whether the invoice's amounts are in a currency other than rupees."
  def foreign_currency?(%Invoice{currency: currency}), do: currency not in [nil, "INR"]

  @doc "An amount in the invoice's currency, in paise at its exchange rate."
  def in_rupees(nil, _invoice), do: 0
  def in_rupees(amount, %Invoice{currency: currency}) when currency in [nil, "INR"], do: amount

  def in_rupees(amount, %Invoice{} = invoice) do
    amount |> exact_rupees(invoice) |> Decimal.round(0) |> Decimal.to_integer()
  end

  # In paise, before rounding.
  defp exact_rupees(amount, invoice), do: Decimal.mult(amount || 0, rate(invoice))

  @doc """
  Converts each line's `keys` to paise. Each key's rounding difference is
  spread a paisa a line, so the lines add up to their converted total and none
  is a paisa or more from its exact value; nothing else is folded in.
  """
  def lines_in_rupees(lines, _keys, %Invoice{currency: currency}) when currency in [nil, "INR"],
    do: lines

  def lines_in_rupees(lines, keys, %Invoice{} = invoice) do
    Enum.reduce(keys, lines, fn key, lines ->
      amounts = lines |> Enum.map(&Map.fetch!(&1, key)) |> amounts_in_rupees(invoice)
      Enum.zip_with(lines, amounts, &Map.put(&1, key, &2))
    end)
  end

  # Moves the lines that rounding took furthest the wrong way back by a paisa,
  # until they add up to the converted total. Only a line that was rounded up is
  # ever lowered, so none goes below zero.
  defp amounts_in_rupees(amounts, invoice) do
    rounded = Enum.map(amounts, &in_rupees(&1, invoice))
    total = amounts |> Enum.sum_by(&(&1 || 0)) |> in_rupees(invoice)
    diff = total - Enum.sum(rounded)
    step = if diff < 0, do: -1, else: 1

    moved =
      amounts
      |> Enum.zip(rounded)
      |> Enum.with_index()
      |> Enum.sort_by(
        fn {{amount, rounded}, _index} ->
          amount |> exact_rupees(invoice) |> Decimal.sub(rounded) |> Decimal.mult(step)
        end,
        {:desc, Decimal}
      )
      |> Enum.take(abs(diff))
      |> MapSet.new(fn {_amounts, index} -> index end)

    rounded
    |> Enum.with_index()
    |> Enum.map(fn {amount, index} -> if index in moved, do: amount + step, else: amount end)
  end

  # The column's default is the float 1.0, which an invoice keeps until it is
  # read back from the database.
  defp rate(%Invoice{exchange_rate: rate}) when is_float(rate), do: Decimal.from_float(rate)
  defp rate(%Invoice{exchange_rate: rate}) when is_integer(rate), do: Decimal.new(rate)
  defp rate(%Invoice{exchange_rate: rate}), do: rate

  # A head's tax as the returns report it: what the invoice charged, or on a
  # reverse-charge invoice the tax the recipient pays.
  defp head(%Invoice{} = invoice, head), do: Payload.reported_tax(invoice, head)

  defp untaxed?(invoice), do: Enum.all?([:cgst, :sgst, :igst], &(head(invoice, &1) == 0))

  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(_value), do: true
end
