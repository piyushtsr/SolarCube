require "test_helper"
require "pdf/reader"

class InstallationHandoverTest < ActionDispatch::IntegrationTest
  setup do
    @password = SecureRandom.hex(24)
    organization = Organization.create!(name: "Sunrise Solar")
    @coordinator = create_staff(organization, :coordinator)
    @technician = create_staff(organization, :technician)
    @job = organization.installation_jobs.create!(
      customer_name: "Élodie Rao", site_address: "12 Sunrise Lane\nPune 411001",
      technician: @technician, status: :approved, review_note: "Internal note: double-check measurements"
    )
    @job.checklist_items.create!(title: "Survey roof", completed_at: Time.current)
    @job.checklist_items.create!(title: "Internal follow-up")
    @job.checklist_items.create!(title: "Test inverter", completed_at: 1.day.ago)
  end

  teardown do
    @job.evidence_photos_blobs.each(&:delete)
  end

  test "a coordinator can download the approved report without photos" do
    sign_in(@coordinator)
    get job_path(@job)
    assert_select "a[href=?][data-turbo='false']", report_path, text: "Download handover PDF"

    get report_path

    assert_response :success
    assert_equal "application/pdf", response.media_type
    assert_match(/\Aattachment;.*installation-handover-#{@job.id}\.pdf/, response.headers.fetch("Content-Disposition"))
    assert_match(/\bno-store\b/, response.headers.fetch("Cache-Control"))
    assert response.body.start_with?("%PDF-")

    text = read_pdf.pages.map(&:text).join("\n")
    ["Installation handover", "Installer: Sunrise Solar", "Customer: Élodie Rao", "Site address: 12 Sunrise Lane",
     "Pune 411001", "Job reference: ##{@job.id}", "Status: Approved", "Completed checklist",
     "1. Survey roof", "2. Test inverter", "No evidence photos attached."].each do |line|
      assert_includes text, line
    end
    assert_operator text.index("Survey roof"), :<, text.index("Test inverter")
    refute_includes text, "Internal note"
    refute_includes text, "Internal follow-up"
    assert_empty embedded_images(read_pdf)
  end

  test "a private evidence photo is embedded in the report" do
    attach_photo(12, created_at: Time.current)
    sign_in(@coordinator)

    get report_path

    assert_response :success
    assert_equal [12], embedded_images(read_pdf).map { |image| image.hash.fetch(:Width) }
  end

  test "only the oldest three photos are included, with attachment ID breaking ties" do
    time = Time.current
    attach_photo(12, created_at: time)
    attach_photo(18, created_at: time - 1.day)
    attach_photo(24, created_at: time)
    attach_photo(30, created_at: time + 1.day)
    sign_in(@coordinator)

    get report_path

    assert_response :success
    pdf = read_pdf
    assert_equal [18, 12, 24], embedded_images(pdf).map { |image| image.hash.fetch(:Width) }
    assert_includes pdf.pages.map(&:text).join("\n"), "Included 3 of 4 evidence photos."
  end

  test "unapproved jobs have no report link or download" do
    sign_in(@coordinator)
    %i[in_progress awaiting_review].each do |status|
      @job.update!(status: status)
      get job_path(@job)
      assert_select "a[href=?]", report_path, count: 0
      get report_path
      assert_response :not_found
    end
  end

  test "only a signed-in coordinator in the job's organization can download" do
    get report_path
    assert_redirected_to new_session_path

    sign_in(@technician)
    get job_path(@job)
    assert_select "a[href=?]", report_path, count: 0
    get report_path
    assert_response :forbidden

    foreign = create_staff(Organization.create!(name: "Hill Solar"), :coordinator)
    sign_in(foreign)
    get report_path
    assert_response :not_found
  end

  private

  def create_staff(organization, role)
    organization.users.create!(email_address: "#{role}-#{organization.id}@example.test", password: @password, role: role)
  end

  def sign_in(user)
    post session_path, params: { email_address: user.email_address, password: @password }
    assert_response :see_other
  end

  def report_path
    handover_job_path(@job, format: :pdf)
  end

  def read_pdf
    PDF::Reader.new(StringIO.new(response.body.b))
  end

  def embedded_images(pdf)
    pdf.pages.flat_map { |page| page.xobjects.values }.select { |object| object.hash[:Subtype] == :Image }
  end

  def attach_photo(width, created_at:)
    png = "\x89PNG\r\n\x1a\n".b
    png << png_chunk("IHDR", [width, 1, 8, 2, 0, 0, 0].pack("NNCCCCC"))
    png << png_chunk("IDAT", Zlib.deflate("\x00" + "\x77\x99\x44" * width))
    png << png_chunk("IEND", "")
    blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(png), filename: "roof.png", content_type: "image/png")
    @job.evidence_photos_attachments.create!(blob: blob, created_at: created_at)
  end

  def png_chunk(type, data)
    [data.bytesize].pack("N") + type + data + [Zlib.crc32(type + data)].pack("N")
  end
end
