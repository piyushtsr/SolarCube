class InstallationJob < ApplicationRecord
  class PhotoStorageError < StandardError; end

  EVIDENCE_PHOTO_LIMIT = 10.megabytes
  EVIDENCE_PHOTO_TYPES = %w[image/jpeg image/png].freeze

  belongs_to :organization, inverse_of: :installation_jobs
  belongs_to :technician, class_name: "User", optional: true
  has_many :checklist_items, inverse_of: :installation_job
  has_many_attached :evidence_photos

  enum :status, { in_progress: "in_progress", awaiting_review: "awaiting_review", approved: "approved" }, validate: true

  validates :customer_name, :site_address, presence: true
  validate :technician_belongs_to_organization, if: -> { technician_id_changed? || organization_id_changed? }

  def add_evidence_photo(upload)
    unless upload.is_a?(ActionDispatch::Http::UploadedFile) && upload.size.positive?
      errors.add(:base, "Choose a JPEG or PNG photo to upload.")
      return false
    end

    if upload.size > EVIDENCE_PHOTO_LIMIT
      errors.add(:base, "The photo must be 10 MB or smaller.")
      return false
    end

    content_type = Marcel::MimeType.for(upload.tempfile)
    unless EVIDENCE_PHOTO_TYPES.include?(content_type)
      errors.add(:base, "The file must contain a JPEG or PNG image.")
      return false
    end

    blob = store_evidence_photo(upload, content_type)
    evidence_photos_attachments.create!(blob: blob)
    true
  end

  def submission_blocker
    return "Only jobs in progress can be submitted for review." unless in_progress?
    return "The job needs at least one checklist item before submission." unless checklist_items.exists?
    return "Complete all checklist items before submitting for review." if checklist_items.exists?(completed_at: nil)
  end

  def submit_for_review
    reason = submission_blocker
    return reject_review(reason) if reason

    update(status: :awaiting_review)
  end

  def approve
    return reject_review("Only jobs awaiting review can be approved.") unless awaiting_review?

    update(status: :approved)
  end

  def send_back(note)
    return reject_review("Only jobs awaiting review can be sent back.") unless awaiting_review?
    return reject_review("Enter a reason for sending this job back.") unless note.is_a?(String) && note.present?

    update(status: :in_progress, review_note: note.strip)
  end

  private

  def store_evidence_photo(upload, content_type)
    upload.rewind
    ActiveStorage::Blob.create_and_upload!(
      io: upload.tempfile, filename: upload.original_filename, content_type: content_type, identify: false
    )
  rescue ActiveStorage::IntegrityError, IOError, SystemCallError
    raise PhotoStorageError, "Could not store the evidence photo"
  end

  def reject_review(message)
    errors.add(:base, message)
    false
  end

  def technician_belongs_to_organization
    return if technician_id.nil?
    return if technician&.technician? && technician.organization_id == organization_id

    errors.add(:technician, "must be a technician in this organization")
  end
end
