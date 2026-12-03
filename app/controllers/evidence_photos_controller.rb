class EvidencePhotosController < ApplicationController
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
    return redirect_to job_path(@job), status: :see_other if saved

    @photo_errors = @job.errors.full_messages
    @checklist_item = @job.checklist_items.build
    render "jobs/show", status: :unprocessable_content
  end

  def show
    job = accessible_jobs.find(params[:job_id])
    photo = job.evidence_photos_attachments.find(params[:id])

    send_data photo.download, type: photo.content_type, disposition: :inline
  rescue ActiveRecord::RecordNotFound, ActiveStorage::FileNotFoundError
    head :not_found
  end
end
