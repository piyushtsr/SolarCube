class InstallationHandoverPdf
  PHOTO_LIMIT = 3
  FONT_PATH = Rails.root.join("vendor/fonts/noto_sans/NotoSans-Regular.ttf").to_s

  attr_reader :skipped_photo_errors

  def initialize(job)
    @job = job
  end

  def render
    @skipped_photo_errors = []
    pdf = Prawn::Document.new(page_size: "A4", margin: 42, info: { Title: "Installation handover" })
    pdf.font FONT_PATH
    pdf.font_size 11

    pdf.text "Installation handover", size: 25
    pdf.move_down 14
    pdf.text "Installer: #{@job.organization.name}"
    pdf.text "Customer: #{@job.customer_name}"
    pdf.text "Site address: #{@job.site_address}"
    pdf.text "Job reference: ##{@job.id}"
    pdf.text "Status: #{@job.status.humanize}"

    pdf.move_down 18
    pdf.text "Completed checklist", size: 16
    pdf.move_down 6
    @job.checklist_items.where.not(completed_at: nil).order(:id).each.with_index(1) do |item, number|
      pdf.text "#{number}. #{item.title}"
    end

    render_photos(pdf)
    pdf.render
  end

  private

  def render_photos(pdf)
    photos = @job.evidence_photos_attachments.order(:created_at, :id)
    total = photos.count
    pdf.move_down 18
    pdf.text "Evidence photos", size: 16
    pdf.move_down 8

    if total.zero?
      pdf.text "No evidence photos attached."
      return
    end

    included = photos.includes(:blob).limit(PHOTO_LIMIT).count { |photo| embed_photo(pdf, photo) }
    pdf.text "Included #{included} of #{total} evidence photos." if included < total
  end

  def embed_photo(pdf, photo)
    pdf.image StringIO.new(photo.download), fit: [pdf.bounds.width, 220], position: :center
    pdf.move_down 12
    true
  rescue ActiveStorage::FileNotFoundError, Prawn::Errors::UnsupportedImageType,
         Prawn::Images::JPG::FormatError, Zlib::Error, ArgumentError, NoMethodError => error
    @skipped_photo_errors << error.class.name
    false
  end
end
