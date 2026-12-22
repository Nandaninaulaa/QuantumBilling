defmodule QuantumBillingWeb.FormatTest do
  use ExUnit.Case, async: true

  alias QuantumBillingWeb.Format

  # 19:30 UTC on 30 November is 01:00 IST on 1 December.
  @late_evening_utc ~U[2026-11-30 19:30:00Z]

  describe "format_local_date/2" do
    test "shows the date on the business's calendar" do
      assert Format.format_local_date(@late_evening_utc, "Asia/Kolkata") == "01 Dec 2026"
      assert Format.format_local_date(@late_evening_utc, "Europe/London") == "30 Nov 2026"
    end

    test "counts a missing or unknown zone as UTC" do
      assert Format.format_local_date(@late_evening_utc, nil) == "30 Nov 2026"
      assert Format.format_local_date(@late_evening_utc, "Mars/Olympus") == "30 Nov 2026"
    end

    test "shows a dash for no time" do
      assert Format.format_local_date(nil, "Asia/Kolkata") == "—"
    end
  end

  describe "relative_time/3" do
    test "counts recent times the same in every zone" do
      now = DateTime.add(@late_evening_utc, 2, :hour)

      assert Format.relative_time(@late_evening_utc, "Asia/Kolkata", now) == "2h ago"
      assert Format.relative_time(@late_evening_utc, nil, now) == "2h ago"
    end

    test "shows a date over a week old on the business's calendar" do
      now = DateTime.add(@late_evening_utc, 10, :day)

      assert Format.relative_time(@late_evening_utc, "Asia/Kolkata", now) == "01 Dec 2026"
      assert Format.relative_time(@late_evening_utc, nil, now) == "30 Nov 2026"
    end

    test "shows a dash for no time" do
      assert Format.relative_time(nil, "Asia/Kolkata") == "—"
    end
  end
end
