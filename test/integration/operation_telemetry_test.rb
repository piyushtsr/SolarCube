require "test_helper"

class OperationTelemetryTest < ActionDispatch::IntegrationTest
  include StaffAuthenticationTestHelper

  setup do
    organization = sign_in_as_staff
    @job = organization.installation_jobs.create!(customer_name: "Private Customer", site_address: "Private Site Address")
  end

  teardown do
    @job.reload.evidence_photos_blobs.each(&:delete)
  end

  test "records an upload outcome and request ID without logging the filename" do
    event, logs = capture_operation do
      post job_evidence_photos_path(@job), params: { photo: photo_upload }, headers: { "X-Request-ID" => "upload-success-test" }
    end

    assert_response :see_other
    assert_equal "upload-success-test", response.headers.fetch("X-Request-ID")
    assert_event event, "photo_upload", "success", 303
    refute_includes logs, "private-roof-photo.png"
    refute_includes event.to_json, @job.customer_name
    refute_includes event.to_json, @job.site_address
  end

  test "a disk storage failure returns a traceable error and preserves existing photos" do
    post job_evidence_photos_path(@job), params: { photo: photo_upload }
    photo_ids = @job.evidence_photos_attachments.pluck(:id)
    disk = ActiveStorage::Blob.service
    original_root = disk.root

    Tempfile.create("blocked-evidence-storage") do |file|
      disk.root = file.path
      assert_no_difference(["ActiveStorage::Attachment.count", "ActiveStorage::Blob.count"]) do
        event, logs = capture_operation do
          post job_evidence_photos_path(@job), params: { photo: photo_upload }, headers: { "X-Request-ID" => "upload-storage-failure-test" }
        end

        assert_response :service_unavailable
        assert_select '[role="alert"] li', /Request ID: upload-storage-failure-test/
        assert_event event, "photo_upload", "failure", 503
        assert_match(/\AErrno::/, event.fetch("error_class"))
        refute_includes logs, "private-roof-photo.png"
        refute_includes event.to_json, file.path
      end
    end
    assert_equal photo_ids, @job.evidence_photos_attachments.pluck(:id)
  ensure
    disk.root = original_root if disk
  end

  test "a rejected upload is distinguishable from a storage failure" do
    event, = capture_operation do
      post job_evidence_photos_path(@job), headers: { "X-Request-ID" => "upload-rejected-test" }
    end

    assert_response :unprocessable_content
    assert_event event, "photo_upload", "rejected", 422
    refute event.key?("error_class")
  end

  test "records PDF success and the deployed digest and distinguishes skipped photos" do
    previous_release = ENV["SOLARCUBE_RELEASE_IMAGE"]
    digest = "sha256:#{'a' * 64}"
    ENV["SOLARCUBE_RELEASE_IMAGE"] = "ghcr.io/example/solarcube@#{digest}"
    post job_evidence_photos_path(@job), params: { photo: photo_upload }
    @job.update!(status: :approved)

    event, = capture_operation { get handover_job_path(@job, format: :pdf), headers: { "X-Request-ID" => "pdf-success-test" } }
    assert_response :success
    assert_equal "application/pdf", response.media_type
    assert_event event, "handover_pdf", "success", 200
    assert_equal digest, event.fetch("release_digest")
    refute_includes event.to_json, "ghcr.io"
    refute_includes event.to_json, @job.customer_name

    @job.evidence_photos_blobs.first.delete
    event, = capture_operation { get handover_job_path(@job, format: :pdf), headers: { "X-Request-ID" => "pdf-partial-test" } }
    assert_response :success
    assert_event event, "handover_pdf", "partial_success", 200
    assert_equal 1, event.fetch("skipped_photos")
    assert_equal ["ActiveStorage::FileNotFoundError"], event.fetch("photo_error_classes")
  ensure
    ENV["SOLARCUBE_RELEASE_IMAGE"] = previous_release
  end

  private

  def photo_upload
    Rack::Test::UploadedFile.new(Rails.root.join("public/icon.png"), "image/png", true, original_filename: "private-roof-photo.png")
  end

  def capture_operation
    output = StringIO.new
    sink = ActiveSupport::Logger.new(output)
    sink.formatter = ActiveSupport::Logger::SimpleFormatter.new
    Rails.logger.broadcast_to(sink)
    yield
    lines = output.string.lines.grep(/"event":"solarcube.operation"/)
    assert_equal 1, lines.size
    json = lines.first[/\{"event":"solarcube\.operation".*\}/]
    [JSON.parse(json), output.string]
  ensure
    Rails.logger.stop_broadcasting_to(sink) if sink
  end

  def assert_event(event, operation, outcome, status)
    assert_equal operation, event.fetch("operation")
    assert_equal outcome, event.fetch("outcome")
    assert_equal response.headers.fetch("X-Request-ID"), event.fetch("request_id")
    assert_equal status, event.fetch("status")
    assert_operator event.fetch("duration_ms"), :>=, 0
  end
end
