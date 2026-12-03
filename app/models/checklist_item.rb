class ChecklistItem < ApplicationRecord
  belongs_to :installation_job, inverse_of: :checklist_items

  validates :title, presence: true
end
