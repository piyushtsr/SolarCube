class AddReviewToInstallationJobs < ActiveRecord::Migration[8.1]
  def change
    add_column :installation_jobs, :status, :string, default: "in_progress", null: false
    add_column :installation_jobs, :review_note, :text
  end
end
