class EvidencePhotosController < ApplicationController
  include OperationTelemetry

  prepend_around_action only: :create do |_controller, action|
    log_operation("photo_upload", &action)
  end

  prepend_before_action :no_store, only: :show
  before_action :require_organization, :require_job_role

  def create
    saved = InstallationJob.transaction do
      @job = accessible_jobs.lock.find(params[:job_id])
      unless @job.in_progress?
        @job.errors.add(:base, "Photos can only be uploaded while the job is in progress.")
        next false
      end

      @job.add_evidence_photo(params[:photo])
    end
    if saved
      @operation_succeeded = true
      return redirect_to job_path(@job), status: :see_other
    end

    render_upload_error(@job.errors.full_messages, status: :unprocessable_content)
  rescue InstallationJob::PhotoStorageError => error
    @operation_failure = error.cause || error
    render_upload_error(["Photo storage is temporarily unavailable. Try again. Request ID: #{request.request_id}."],
      status: :service_unavailable)
  end

  def show
    job = accessible_jobs.find(params[:job_id])
    photo = job.evidence_photos_attachments.find(params[:id])

    send_data photo.download, type: photo.content_type, disposition: :inline
  rescue ActiveRecord::RecordNotFound, ActiveStorage::FileNotFoundError
    head :not_found
  end

  private

  def render_upload_error(messages, status:)
    @photo_errors = messages
    @checklist_item = @job.checklist_items.build
    render "jobs/show", status: status
  end
end
