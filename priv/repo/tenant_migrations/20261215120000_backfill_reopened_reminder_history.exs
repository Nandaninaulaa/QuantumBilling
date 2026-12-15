defmodule QuantumBilling.Repo.TenantMigrations.BackfillReopenedReminderHistory do
  use Ecto.Migration

  def up do
    # Reopening clears completed_at. Use the earliest matching successor
    # created before the last update of a reopened task.
    execute("""
    UPDATE "#{prefix()}"."compliance_tasks" AS original
    SET repeat_scheduled_at = (
        SELECT min(candidate.inserted_at) FROM "#{prefix()}"."compliance_tasks" AS candidate
        WHERE candidate.id > original.id
          AND candidate.inserted_at >= original.inserted_at
          AND candidate.inserted_at <= original.updated_at
          AND candidate.private = original.private
          AND candidate.title = original.title
          AND candidate.kind = original.kind
          AND candidate.repeat = original.repeat
          AND candidate.created_by_id IS NOT DISTINCT FROM original.created_by_id
          AND candidate.notes IS NOT DISTINCT FROM original.notes
          AND candidate.category = original.category
          AND candidate.custom_category IS NOT DISTINCT FROM original.custom_category
          AND candidate.due_date = (original.due_date + CASE original.repeat
            WHEN 'weekly' THEN interval '7 days'
            WHEN 'monthly' THEN interval '1 month'
            WHEN 'quarterly' THEN interval '3 months'
            WHEN 'yearly' THEN interval '1 year'
          END)::date
      )
    WHERE original.repeat_scheduled_at IS NULL
      AND original.completed_at IS NULL
      AND original.inserted_at <= (
        SELECT inserted_at FROM "#{prefix()}".schema_migrations WHERE version = 20261203080057
      )
      AND original.repeat IN ('weekly', 'monthly', 'quarterly', 'yearly')
    """)
  end

  # The marker prevents duplicate reminders. Rolling back must not discard it.
  def down, do: :ok
end
