# 🌱 NurtureLeaf

### Smart Plant Care & Gardening Platform

NurtureLeaf is a plant-care and gardening platform designed to help users discover, manage, and care for their plants. It aims to make indoor gardening easier through plant information, personalized plant management, intelligent care assistance, and future AI-powered features.

**Live Website:** https://manishkumarsingh22.github.io/NurtureLeaf/

---

## 📖 About the Project

Taking care of plants requires proper knowledge of watering, sunlight, soil conditions, temperature, and maintenance. NurtureLeaf brings essential plant-care information and management features together in one platform.

The project is being developed incrementally, starting with a plant information website and evolving into a database-driven plant-care ecosystem.

## ✨ Features

### Currently Implemented

- **Plant Catalog:** Explore a collection of indoor and household plants.
- **Plant Information:** Access descriptions, watering requirements, sunlight needs, soil information, and care tips.
- **Nurtura Chatbot:** Get assistance with plant-related questions.
- **My Plants:** Maintain a personal collection of saved plants.
- **User Authentication:** Register and log in using email and password.
- **Email Verification:** Verify accounts through Supabase confirmation emails.
- **Password Recovery:** Password recovery functionality.
- **Responsive Interface:** Access the website across different screen sizes.

### Under Development

- Dynamic plant catalog powered by Supabase.
- Plant category filtering and advanced search.
- Cloud-based My Plants synchronization.
- Personalized watering and fertilizing reminders.
- Plant-care activity tracking.
- AI-powered plant identification.
- Leaf disease detection and care recommendations.
- Plant and gardening essentials marketplace.
- Seller registration and product management.
- Smart plant monitoring using IoT devices.

## 🛠️ Technology Stack

| Technology | Purpose |
|---|---|
| HTML5 | Website structure |
| CSS3 | Styling and responsive design |
| JavaScript | Frontend functionality |
| Supabase | Authentication and database |
| PostgreSQL | Relational database |
| Git & GitHub | Version control |
| GitHub Pages | Website hosting |

### Planned Technologies

Additional technologies and services will be evaluated as AI, marketplace, and IoT functionality is developed.

---

## 🏗️ Project Architecture

NurtureLeaf currently follows a frontend-based architecture with Supabase authentication and a PostgreSQL database foundation.

```text
NurtureLeaf
│
├── Frontend
│   ├── index.html
│   ├── login.html
│   ├── otp.html
│   ├── dashboard.html
│   ├── dashboard.js
│   ├── style.css
│   ├── style-login.css
│   └── style-dashboard.css
│
├── Supabase
│   ├── supabase-config.js
│   └── supabase/
│       ├── README.md
│       └── migrations/
│           └── 0001_nurtureleaf_phase1a_schema.sql
│
├── Plant Images
│
└── README.md
```

*Note: `catalog-service.js` is currently being developed as part of the database integration phase.*

## 🗄️ Database Structure

NurtureLeaf uses Supabase PostgreSQL.

The initial database migration establishes eight tables:

| Table | Purpose |
|---|---|
| `profiles` | User profile information |
| `plant_categories` | Plant categories |
| `plants` | Plant information and care data |
| `plant_categories_mapping` | Plant-category relationships |
| `user_plants` | User-specific plant collections |
| `care_guides` | Plant-care guides |
| `care_logs` | Plant-care activity records |
| `reminders` | Scheduled plant-care reminders |

### Database Security

- Row Level Security (RLS).
- User-specific data access.
- Authentication-based permissions.
- Database triggers and constraints.
- Protected user profile operations.

## 🚀 Getting Started

### Prerequisites

- A modern web browser.
- Git installed on your computer.
- A Supabase account.
- A code editor such as VS Code.

### 1. Clone the Repository

```bash
git clone https://github.com/ManishkumarSingh22/NurtureLeaf.git
```

### 2. Open the Project

```bash
cd NurtureLeaf
```

Open the project folder in your preferred code editor.

### 3. Configure Supabase

Create a Supabase project and configure the following values in `supabase-config.js`:

```javascript
const SUPABASE_URL = "YOUR_SUPABASE_PROJECT_URL";

const SUPABASE_PUBLISHABLE_KEY =
    "YOUR_SUPABASE_PUBLISHABLE_OR_ANON_KEY";
```

Only use the public publishable key or legacy anon key in frontend code.

**Never expose your Supabase service role key, secret keys, or database password.**

### 4. Configure the Database

Run the initial migration from:

```text
supabase/migrations/0001_nurtureleaf_phase1a_schema.sql
```

Execute it using the Supabase SQL Editor.

### 5. Run Locally

You can use Python's built-in HTTP server:

```bash
python -m http.server 5500
```

Open:

```text
http://localhost:5500/
```

### 6. Deployment

The project is hosted using GitHub Pages.

Repository:

https://github.com/ManishkumarSingh22/NurtureLeaf

Live website:

https://manishkumarsingh22.github.io/NurtureLeaf/

---

## 🔒 Authentication

NurtureLeaf uses Supabase Authentication for:

- User registration.
- Email confirmation.
- Password-based login.
- Session management.
- Password recovery.
- Protected dashboard access.
- Secure logout.

The authentication system uses Supabase Auth sessions rather than manually maintained authentication flags.

## 🗺️ Development Roadmap

| Phase | Development Area | Status |
|---|---|---|
| Phase 0 | Website stabilization | Completed |
| Phase 1A | Supabase database foundation | Completed |
| Phase 1B | Authentication integration | Deployed |
| Phase 1C | Authentication testing | In progress |
| Phase 2 | Database-driven plant catalog | In progress |
| Phase 3 | Plant-care management | Planned |
| Phase 4 | AI plant identification and disease detection | Planned |
| Phase 5 | Plant and gardening marketplace | Planned |
| Phase 6 | IoT-based smart plant monitoring | Planned |
| Phase 7 | Final testing and optimization | Planned |

## 🎯 Project Vision

The long-term vision of NurtureLeaf is to build an integrated gardening ecosystem that connects plant owners, gardening enthusiasts, plant sellers, and smart plant-care technologies.

From discovering plants to monitoring their health, NurtureLeaf aims to make plant care more accessible, intelligent, and convenient.

---

## 👨‍💻 Developer

**Manishkumar U. Singh**

- GitHub: [ManishkumarSingh22](https://github.com/ManishkumarSingh22)
- LinkedIn: [Manishkumar Singh](https://www.linkedin.com/in/manishkumarsingh22/)
- Portfolio: [Personal Portfolio](https://manishkumarsingh22.github.io/Portfolio/)

---

⭐ If you find NurtureLeaf interesting, consider giving the repository a star!