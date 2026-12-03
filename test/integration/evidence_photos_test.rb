require "test_helper"

class EvidencePhotosTest < ActionDispatch::IntegrationTest
  setup do
    @password = SecureRandom.hex(24)
    @organization = Organization.create!(name: "Sunrise Solar")
    @coordinator = create_staff(@organization, "coordinator", :coordinator)
    @technician = create_staff(@organization, "technician", :technician)
    @job = @organization.installation_jobs.create!(customer_name: "Asha Rao", site_address: "12 Sunrise Lane", technician: @technician)
  end

  teardown do
    @job.reload.evidence_photos_blobs.each(&:delete)
  end

  test "the assigned technician and coordinator can append photos and retrieve private image bytes" do
    sign_in(@technician)
    get job_path(@job)
    assert_select "form[action=?][enctype='multipart/form-data']", job_evidence_photos_path(@job) do
      assert_select "label", "Evidence photo"
      assert_select "input[type='file'][name='photo']:not([multiple])"
    end

    assert_difference(-> { @job.evidence_photos_attachments.count }, 1) do
      upload_png
      assert_response :see_other
      assert_redirected_to job_path(@job)
    end
    first_photo = @job.evidence_photos_attachments.first
    follow_redirect!
    assert_select "img[src=?]", job_evidence_photo_path(@job, first_photo)

    sign_in(@coordinator)
    assert_difference(-> { @job.evidence_photos_attachments.count }, 1) { upload_png }
    assert_response :see_other
    get job_evidence_photo_path(@job, first_photo)
    assert_response :success
    assert_equal "image/png", response.media_type
    assert_equal File.binread(Rails.root.join("public/icon.png")), response.body.b
    assert_match(/\bno-store\b/, response.headers.fetch("Cache-Control"))
    assert_match(/\Ainline/, response.headers.fetch("Content-Disposition"))

    helpers = Rails.application.routes.url_helpers
    refute_respond_to helpers, :rails_service_blob_path
    refute_respond_to helpers, :rails_disk_service_path
  end

  test "an unsupported file and an oversized file leave existing photos unchanged" do
    sign_in(@technician)
    upload_png
    first_photo = @job.evidence_photos_attachments.first

    Tempfile.create(["not-a-photo", ".png"]) do |file|
      file.write("This is plain text even though the filename and MIME type say PNG.")
      file.flush
      assert_rejected_upload(file.path, /must contain a JPEG or PNG image/)
    end

    Tempfile.create(["oversized-photo", ".png"]) do |file|
      file.binmode
      file.write(File.binread(Rails.root.join("public/icon.png")))
      file.truncate(10.megabytes + 1)
      file.flush
      assert_rejected_upload(file.path, /10 MB or smaller/)
    end

    assert_equal [first_photo.id], @job.evidence_photos_attachments.pluck(:id)
    get job_evidence_photo_path(@job, first_photo)
    assert_response :success
  end

  test "photos are viewable during review and approval while uploads are blocked" do
    sign_in(@coordinator)
    upload_png
    photo = @job.evidence_photos_attachments.first

    %i[awaiting_review approved].each do |status|
      @job.update!(status: status)
      assert_no_difference(["ActiveStorage::Attachment.count", "ActiveStorage::Blob.count"]) do
        upload_png
        assert_response :unprocessable_content
        assert_select '[role="alert"] li', /only be uploaded while the job is in progress/
        assert_select "form[action=?]", job_evidence_photos_path(@job), count: 0
      end
      get job_evidence_photo_path(@job, photo)
      assert_response :success
    end
  end

  test "signed-out and foreign staff cannot retrieve photos or upload to the job" do
    sign_in(@coordinator)
    upload_png
    photo = @job.evidence_photos_attachments.first
    photo_path = job_evidence_photo_path(@job, photo)
    other_job = @organization.installation_jobs.create!(customer_name: "Dev Shah", site_address: "8 Hill Road")
    get job_evidence_photo_path(other_job, photo)
    assert_response :not_found

    delete session_path
    get photo_path
    assert_redirected_to new_session_path
    assert_match(/\bno-store\b/, response.headers.fetch("Cache-Control"))
    assert_no_difference("ActiveStorage::Attachment.count") do
      upload_png
      assert_redirected_to new_session_path
    end

    foreign = create_staff(Organization.create!(name: "Hill Solar"), "foreign", :coordinator)
    sign_in(foreign)
    get photo_path
    assert_response :not_found
    assert_no_difference("ActiveStorage::Attachment.count") do
      upload_png
      assert_response :not_found
    end
  end

  test "the previous technician's live session loses access after reassignment" do
    sign_in(@technician)
    upload_png
    photo = @job.evidence_photos_attachments.first
    photo_path = job_evidence_photo_path(@job, photo)
    get photo_path
    assert_response :success

    replacement = create_staff(@organization, "replacement", :technician)
    open_session do |coordinator_session|
      coordinator_session.post session_path, params: { email_address: @coordinator.email_address, password: @password }
      coordinator_session.patch assignment_job_path(@job), params: { job_assignment: { technician_id: replacement.id } }
      assert_equal 303, coordinator_session.response.status
    end

    get photo_path
    assert_response :not_found
    assert_no_difference("ActiveStorage::Attachment.count") do
      upload_png
      assert_response :not_found
    end

    sign_in(replacement)
    get photo_path
    assert_response :success
  end

  private

  def create_staff(organization, name, role)
    organization.users.create!(email_address: "#{name}@example.test", password: @password, role: role)
  end

  def sign_in(user)
    post session_path, params: { email_address: user.email_address, password: @password }
    assert_response :see_other
  end

  def upload_png
    photo = fixture_file_upload(Rails.root.join("public/icon.png"), "text/plain")
    post job_evidence_photos_path(@job), params: { photo: photo }
  end

  def assert_rejected_upload(path, message)
    assert_no_difference(["ActiveStorage::Attachment.count", "ActiveStorage::Blob.count"]) do
      post job_evidence_photos_path(@job), params: { photo: fixture_file_upload(path, "image/png") }
      assert_response :unprocessable_content
      assert_select '[role="alert"] li', message
    end
  end
end
