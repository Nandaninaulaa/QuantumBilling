defmodule QuantumBilling.Repo.TenantMigrations.AddQuotationRevisions do
  use Ecto.Migration

  def up do
    alter table(:quotations) do
      add :revision, :integer, null: false, default: 1
      add :accepted_revision, :integer
      add :accepted_total, :bigint
      add :accepted_at, :utc_datetime
    end

    # A later restore or bin operation may have changed updated_at.
    # Legacy acceptance times are unknown.
    execute """
    UPDATE "#{prefix()}".quotations
    SET accepted_revision = revision,
        accepted_total = grand_total
    WHERE status = 'Accepted'
    """
  end

  def down do
    alter table(:quotations) do
      remove :accepted_at
      remove :accepted_total
      remove :accepted_revision
      remove :revision
    end
  end
end
