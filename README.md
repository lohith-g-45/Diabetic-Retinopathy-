# DR Screen

DR Screen is an Android Flutter application for recording diabetic-retinopathy screening visits and running an on-device retinal-image classification model. A clinician can create patient records, capture or select a fundus image, save visit details, and review the model's screening result and confidence later.

The application is intended as a screening aid. Its own UI states that predictions are estimates and not clinical diagnoses.

## Problem Statement

Manual screening workflows often separate patient records, visit notes, images, and screening results. That makes it harder to keep a patient's history together and can add friction to reviewing previous visits. DR Screen provides one local workflow for associating those records and running an included model without sending the image to a project-owned backend.

## Solution

The app authenticates a user with Firebase Authentication, stores patient and visit records in a local SQLite database, and copies selected images into application storage. When a visit is saved, the image is preprocessed and passed to the bundled TensorFlow Lite interpreter. The result is stored with the image and displayed in the patient's visit history.

## Key Features

- Email/password account creation and sign-in through Firebase Authentication.
- Patient creation, editing, deletion, and search by name.
- Patient fields for name, age, gender, phone number, and creation time.
- Visit records with date, eye side, optional notes, image source, and local image path.
- Retina image capture with the camera or selection from the gallery.
- On-device binary classification with `No DR` and `Referable DR` labels.
- Confidence display for the predicted label and stored model version.
- Patient and visit history review, including the original image and diagnosis.
- Explicit deletion of linked visits, images, diagnoses, and best-effort local image cleanup.

## Key Technical Highlights

- The model is bundled as `assets/models/dr_model.tflite`; inference does not require a project API server.
- Image preprocessing includes black-border cropping, resize to `224 x 224`, CLAHE-style lightness enhancement, and `0-1` normalization.
- The SQLite layer enables foreign keys and uses transactions when deleting a patient and its related records.
- Analysis failure does not discard a saved visit or image; the app reports the failure and keeps the captured record.

## Technology Stack

| Area | Technologies |
| --- | --- |
| Application | Flutter, Dart |
| Authentication | Firebase Core, Firebase Authentication |
| Local database | SQLite through `sqflite` and `path` |
| Machine learning | TensorFlow Lite through `tflite_flutter` |
| Image processing | Dart `image` package |
| Image input and storage | `image_picker`, `permission_handler`, `path_provider` |
| Formatting and UI | Material Flutter widgets, `intl` |
| Testing | `flutter_test`, `sqflite_common_ffi`, Flutter integration tests |

## System Architecture

```mermaid
flowchart TD
	User[Clinician] --> UI[Flutter Android UI]
	UI --> Auth[Firebase Authentication]
	UI --> LocalDB[(SQLite database)]
	UI --> Files[Application documents / retina_images]
	UI --> Picker[Camera or gallery]
	Picker --> Files
	Files --> Preprocess[Crop, resize, CLAHE, normalize]
	Preprocess --> TFLite[Bundled TensorFlow Lite model]
	TFLite --> Result[No DR or Referable DR + confidence]
	Result --> LocalDB
	LocalDB --> UI
```

Firebase is used for authentication only in the implemented code. Patient data, visit data, images, and diagnoses are stored locally on the device.

## Project Workflow

1. The app initializes Firebase and opens the splash/authentication flow.
2. The user signs up or signs in with email and password.
3. The dashboard loads patients from SQLite and supports name search.
4. The user creates or opens a patient record and starts a new visit.
5. A retinal image is captured with the camera or selected from the gallery. The app requests the relevant permission first.
6. The visit and copied image are saved locally.
7. The inference service crops the image border, resizes it to `224 x 224`, applies contrast enhancement, normalizes the pixels, and runs the TFLite model.
8. The prediction, confidence, and model version are saved in SQLite and shown to the user.
9. The patient profile and visit detail screens provide access to the image, notes, source, and saved result.

## Repository Structure

```text
dr_screening_app/
├── assets/
│   ├── icon/                 # Application icon assets
│   └── models/dr_model.tflite # Bundled TensorFlow Lite model
├── integration_test/
│   └── model_verification_test.dart
├── lib/
│   ├── db/database_helper.dart
│   ├── models/               # Patient, visit, image, and diagnosis models
│   ├── screens/              # Authentication, patient, visit, and image flows
│   ├── services/             # Firebase auth and TFLite inference
│   ├── theme/                # Material theme
│   ├── utils/                # Date formatting helpers
│   ├── firebase_options.dart
│   └── main.dart
├── test/
│   ├── db_test.dart
│   └── widget_test.dart
├── android/                  # Android application and Firebase configuration
├── pubspec.yaml              # Dependencies, assets, and Flutter configuration
└── analysis_options.yaml     # Dart analysis rules
```

## Prerequisites

- Flutter SDK compatible with the Dart constraint in `pubspec.yaml` (`^3.12.2`).
- Android Studio or Android SDK with an emulator or physical Android device.
- A Firebase project with Email/Password sign-in enabled.
- A Firebase Android app configured for this project. The repository already contains generated Firebase options and `android/app/google-services.json`, but a different Firebase project requires regenerating both configurations.

The current Firebase options explicitly support Android. iOS, web, macOS, Windows, and Linux are not configured by `firebase_options.dart`.

## Installation and Setup

Clone the repository and install Flutter dependencies:

```bash
git clone https://github.com/lohith-g-45/Diabetic-Retinopathy-.git
cd Diabetic-Retinopathy-
flutter pub get
```

In the Firebase Console:

1. Open the Firebase project configured for the app, or create a project of your own.
2. Add an Android app using the package/application ID configured under `android/app`.
3. Enable the Email/Password provider under Firebase Authentication.
4. If using another Firebase project, replace the generated Android configuration by running the FlutterFire configuration workflow and placing the resulting files in the expected locations.

No `.env` file or runtime API key is required by the current application code. Firebase configuration is compiled into the generated platform configuration files; do not publish credentials for an unrelated project or commit additional secrets.

## Running the Project

Check the connected device and run the Android app:

```bash
flutter devices
flutter run
```

For a release APK:

```bash
flutter build apk --release
```

## Usage

1. Launch the app on Android.
2. Create an account or sign in.
3. Add a patient and enter the required demographic information.
4. Open the patient and select **New Visit**.
5. Capture a photo or choose one from the gallery, select the left or right eye, and optionally add notes.
6. Save the visit and review the on-device screening result.
7. Open the visit later to review the stored image, source, confidence, model version, and notes.

## Database

The app uses a local SQLite database named `dr_screening_app.db`. The schema currently contains:

| Table | Important fields | Relationship |
| --- | --- | --- |
| `patients` | `id`, `name`, `age`, `gender`, `phone`, `created_at` | Parent of visits |
| `visits` | `id`, `patient_id`, `visit_date`, `eye_side`, `notes` | Belongs to a patient |
| `images` | `id`, `visit_id`, `local_file_path`, `source`, `timestamp` | Belongs to a visit |
| `diagnoses` | `id`, `image_id`, `prediction`, `confidence`, `model_version` | Belongs to an image |

Foreign-key enforcement is enabled. Patient and visit deletion is performed explicitly in a transaction because the schema does not define `ON DELETE CASCADE`; linked image files are then removed on a best-effort basis.

## Machine Learning / AI

The repository includes `dr_model.tflite` and loads it with `tflite_flutter`. The inference service identifies the model version as `mobilenetv2-aptos-v1` and performs binary classification:

- `No DR`
- `Referable DR`

The model input is prepared as follows:

1. Decode the selected image.
2. Crop non-content black borders using a brightness tolerance.
3. Resize to `224 x 224` pixels.
4. Apply CLAHE-style contrast enhancement to the HSL lightness channel.
5. Normalize RGB values to the `0-1` range.
6. Run the TensorFlow Lite interpreter and compare the output with a `0.5` threshold.

The service treats the raw model output as the probability of `Referable DR` and converts it to the probability of the predicted label for `No DR` results. The exact training pipeline, dataset split, training code, and evaluation metrics are not included in this repository. The implementation comments note that the CLAHE parameters are a best-effort port because those values are not stored in the compiled model.

## Results and Performance

No reliable accuracy, precision, recall, F1 score, latency, or other production performance metrics are documented in the repository. The integration test verifies that the model loads and produces expected labels for two externally supplied sample paths, but it is not a published model evaluation.

## Security and Privacy Considerations

- Authentication uses Firebase Email/Password authentication.
- Retinal images and clinical records are stored locally in the app's SQLite database and application documents directory.
- The repository does not implement a backend authorization layer, cloud database rules, encryption-at-rest policy, audit logging, or role-based access control.
- This application should not be treated as a clinical diagnosis system without appropriate clinical validation, privacy review, and regulatory assessment.

## Error Handling

- Invalid image files raise a decode error in the inference service.
- Camera and gallery permission failures are shown in the UI, with a settings action for permanently denied permissions.
- Firebase authentication errors are mapped to user-readable messages for common error codes.
- If inference fails after a visit and image have been saved, the app retains those records and reports that analysis failed.
- Missing image files are rendered with a broken-image fallback rather than crashing the detail screen.

## Testing

Run the unit and widget tests with:

```bash
flutter test
```

`test/db_test.dart` exercises patient, visit, image, diagnosis, and patient-name search operations using the FFI-backed SQLite implementation. `test/widget_test.dart` is the default Flutter counter smoke test and is not an application-specific UI test.

The model verification test requires a real Android device or compatible integration-test environment, the TFLite runtime, and two files at the paths defined in the test:

```text
/sdcard/Download/no_dr_test_case.jpg
/sdcard/Download/referable_dr_test_case.jpg
```

Run it with:

```bash
flutter test integration_test/model_verification_test.dart
```

The sample images and their labels are not included in the repository, so this integration test cannot run successfully until those device files are provided.

## Limitations

- Android is the only configured target platform.
- The application has no server-side API or multi-device synchronization.
- Model training and validation code, dataset files, and verified metrics are absent.
- The inference preprocessing contains documented assumptions about the original CLAHE configuration.
- The default widget test is still the generated counter example.
- Firebase configuration is project-specific and currently committed as generated Android/Dart configuration.
- The application does not provide clinical diagnosis, treatment recommendations, or a documented regulatory workflow.

## Future Improvements

- Add application-specific widget and end-to-end tests for authentication, patient management, image capture, and visit review.
- Reproduce and document the model training and validation pipeline, including dataset provenance and clinically meaningful metrics.
- Verify the preprocessing parameters against the model trainer and add automated regression fixtures.
- Add a deliberate data-protection strategy, including encryption, access control, audit logging, and a reviewed retention policy.
- Add supported-platform configuration and CI checks if iOS or other targets are required.
- Consider a secure, authenticated synchronization service if records must be shared across devices.

