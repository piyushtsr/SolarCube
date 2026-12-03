class Organization < ApplicationRecord
  has_many :users, inverse_of: :organization
  has_many :installation_jobs, inverse_of: :organization

  validates :name, presence: true
end
