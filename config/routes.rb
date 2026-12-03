Rails.application.routes.draw do
  resource :session, only: %i[new create destroy]
  root "jobs#index"

  resources :jobs, only: %i[index new create show] do
    patch :assignment, on: :member
    patch :submit_for_review, on: :member
    patch :approve, on: :member
    patch :send_back, on: :member
    get :handover, on: :member
    resources :checklist_items, only: %i[create update]
    resources :evidence_photos, only: %i[create show]
  end

  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  # Render dynamic PWA files from app/views/pwa/* (remember to link manifest in application.html.erb)
  # get "manifest" => "rails/pwa#manifest", as: :pwa_manifest
  # get "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker
end
