// Public job terms for CV searches. Keep both sides of the request in sync.
// The source of these spellings is the product vocabulary, never uploaded documents.
// After a change, run scripts/sync-cv-search-terms.py and its check mode.
const terms = `Software Engineer|مهندس برمجيات|مهندسة برمجيات
Software Developer|مطور برمجيات|مطورة برمجيات
Business Developer|مطور أعمال|مطورة أعمال
Business Development Specialist|أخصائي تطوير أعمال|أخصائية تطوير أعمال
Data Analyst|محلل بيانات|محللة بيانات|محلل البيانات|محللة البيانات
Accountant|محاسب|محاسبة
Financial Analyst|محلل مالي|محللة مالية
Cybersecurity Analyst|Cyber Security Analyst|محلل أمن سيبراني|محللة أمن سيبراني
Civil Engineer|مهندس مدني|مهندسة مدنية
Mechanical Engineer|مهندس ميكانيكي|مهندسة ميكانيكية
Electrical Engineer|مهندس كهربائي|مهندسة كهربائية|مهندس كهرباء|مهندسة كهرباء
Paralegal|مساعد قانوني|مساعدة قانونية
Registered Nurse|ممرض مسجل|ممرضة مسجلة
Pharmacist|صيدلي|صيدلاني|صيدلانية
Dentist|طبيب أسنان|طبيبة أسنان
Human Resources Specialist|HR Specialist|أخصائي موارد بشرية|أخصائية موارد بشرية
Recruiter|أخصائي توظيف|أخصائية توظيف
Customer Service Representative|ممثل خدمة عملاء|ممثلة خدمة عملاء
Procurement Specialist|أخصائي مشتريات|أخصائية مشتريات
Project Manager|مدير مشروع|مديرة مشروع|مدير مشاريع|مديرة مشاريع
Receptionist|موظف استقبال|موظفة استقبال
Systems Analyst|System Analyst|محلل نظم|محللة نظم|محلل أنظمة|محللة أنظمة

Software Engineering|هندسة البرمجيات|Software Development|تطوير البرمجيات
Software Architect|معماري برمجيات|مهندس معماري للبرمجيات
Systems Engineer|System Engineer|مهندس نظم|مهندس أنظمة|مهندسة نظم
Systems Administrator|System Administrator|مسؤول أنظمة|مدير أنظمة
Application Developer|Applications Developer|مطور تطبيقات|مطورة تطبيقات
Mobile Developer|Mobile App Developer|Mobile Application Developer|Mobile Software Engineer|مطور تطبيقات الجوال
iOS Developer|iOS Engineer|iOS Software Engineer|مطور تطبيقات iOS
Android Developer|Android Engineer|Android Platform Engineer|مطور تطبيقات أندرويد
Backend Engineer|Back End Engineer|Back-End Engineer|مهندس نظم خلفية
Backend Developer|Back End Developer|Back-End Developer|مطور واجهات خلفية
Frontend Developer|Front End Developer|Front-End Developer|مطور واجهات أمامية
Frontend Engineer|Front End Engineer|Front-End Engineer|مهندس واجهات أمامية
Full Stack Developer|Full-Stack Developer|Fullstack Developer|مطور ويب متكامل|مطور متكامل
Full Stack Engineer|Full-Stack Engineer|Full Stack Software Engineer|Full Stack Web Developer
Web Developer|Web Designer|Web Engineer|مطور ويب|مطورة ويب|مطور مواقع|مصمم مواقع
Python Developer|Java Developer|JavaScript Developer|TypeScript Developer|Swift Developer|Kotlin Developer
Rust Developer|Go Developer|Ruby Developer|React Developer|C++ Developer|C# Developer|.NET Developer
PHP Developer|Flutter Developer|SQL Developer|Node.js Developer|Swift Compiler Engineer|Compiler Engineer
Application Support Engineer|Application Support Analyst|مهندس دعم التطبيقات
Game Developer|Game Designer|مطور ألعاب|مصمم ألعاب
Platform Engineer|Site Reliability Engineer|SRE|Reliability Engineer|DevOps Engineer|DevSecOps Engineer
CI/CD Engineer|Build Engineer|Release Engineer|Kubernetes Platform Engineer|Automation Engineer
Cloud Engineer|Cloud Architect|Cloud Infrastructure Engineer|Cloud Platform Engineer|مهندس سحابة|مهندس حوسبة سحابية
Software Tester|Test Engineer|Software Test Engineer|Software QA Engineer|QA Engineer|QA Tester|مختبر برمجيات|مهندس اختبار برمجيات
Quality Assurance Engineer|Quality Assurance Analyst|Quality Assurance Specialist|Quality Assurance|ضمان الجودة
UI Designer|UX Designer|UI/UX Designer|UX/UI Designer|User Experience Designer|UX Researcher|مصمم تجربة المستخدم|مصمم واجهات المستخدم
Product Designer|Product Manager|Product Owner|Product Analyst|مصمم منتجات|مدير منتج|مديرة منتج|مدير منتجات|مالك المنتج
Engineering Manager|Technical Program Manager|Technical Project Manager|مدير هندسة|مدير مشروع تقني
IT Manager|IT Specialist|IT Technician|IT Support|IT Support Specialist|IT Support Engineer|IT Help Desk|IT Consultant
مدير تقنية المعلومات|أخصائي تقنية معلومات|أخصائية تقنية معلومات|فني تقنية معلومات|دعم فني|فني دعم فني|مهندس دعم فني
Technical Support|Technical Support Specialist|Technical Support Engineer|Help Desk Technician|Support Engineer
Network Engineer|Network Administrator|Network Technician|مهندس شبكات|مدير شبكات|فني شبكات
Information Systems|Computer Science|Computer Engineer|Computer Engineering|نظم المعلومات|علوم الحاسب|علوم الحاسب الآلي|مهندس حاسب
Cybersecurity|Cyber Security|Information Security|أمن المعلومات|الأمن السيبراني
Cybersecurity Engineer|Security Engineer|Information Security Engineer|Cloud Security Engineer|مهندس أمن سيبراني|مهندس أمن معلومات
Cybersecurity Specialist|Information Security Specialist|Information Security Analyst|Security Analyst|SOC Analyst
أخصائي أمن سيبراني|أخصائية أمن سيبراني|أخصائي أمن معلومات|محلل أمن معلومات
Solutions Architect|Solution Architect|Enterprise Architect|Data Architect|معماري حلول|مهندس حلول
Database Administrator|Database Developer|مسؤول قواعد بيانات|مدير قواعد بيانات
Data Scientist|Data Engineer|Data Science|Data Analytics|Data Management|Data Entry Clerk|Data Entry
عالم بيانات|عالمة بيانات|مهندس بيانات|مهندسة بيانات|علم البيانات|تحليل البيانات|إدارة البيانات|مدخل بيانات|مدخلة بيانات
Business Analyst|Business Systems Analyst|Business Intelligence Analyst|Business Intelligence Developer|Business Intelligence
محلل أعمال|محللة أعمال|تحليل الأعمال|محلل نظم أعمال|محلل ذكاء أعمال|ذكاء الأعمال
AI Engineer|Artificial Intelligence Engineer|AI Developer|AI Researcher|AI Specialist|AI Software Engineer
مهندس ذكاء اصطناعي|مهندسة ذكاء اصطناعي|مطور ذكاء اصطناعي|باحث ذكاء اصطناعي|أخصائي ذكاء اصطناعي
Machine Learning Engineer|Machine Learning Scientist|ML Engineer|Machine Learning|Artificial Intelligence
مهندس تعلم آلي|مهندس تعلم الآلة|باحث تعلم آلي|تعلم الآلة|الذكاء الاصطناعي
Research Engineer|Research Scientist|NLP Engineer|Computer Vision Engineer|Deep Learning Engineer|MLOps Engineer
باحث علمي|مهندس أبحاث|مهندس رؤية حاسوبية|مهندس معالجة اللغة الطبيعية
Analytics Engineer|Statistician|Mathematician|إحصائي|أخصائي إحصاء|محلل إحصائي
Digital Transformation Specialist|Digital Transformation Manager|أخصائي تحول رقمي|مدير التحول الرقمي
Technical Writer|Technical Consultant|كاتب تقني|كاتبة تقنية|مستشار تقني

Engineer|مهندس|مهندسة|Engineering|الهندسة
Project Engineer|Project Engineering|مهندس مشاريع|مهندسة مشاريع|مهندس مشروع|مهندسة مشروع
Site Engineer|Site Manager|Construction Manager|Construction Engineer|مهندس موقع|مدير موقع|مدير إنشاءات|مهندس إنشاءات
Structural Engineer|Architect|Architectural Engineer|Interior Designer|مهندس إنشائي|مهندس معماري|مهندسة معمارية|مصمم داخلي
Planning Engineer|Project Controls Engineer|Project Planner|مهندس تخطيط|مهندس تحكم بالمشاريع
Project Coordinator|PMO Specialist|PMO Manager|Project Management|Program Manager|Program Coordinator|Portfolio Manager
منسق مشاريع|منسقة مشاريع|أخصائي إدارة المشاريع|إدارة المشاريع|مدير برنامج|مدير برامج|مدير محفظة
Industrial Engineer|Production Engineer|Process Engineer|Manufacturing Engineer|مهندس صناعي|مهندس إنتاج|مهندس عمليات|مهندس تصنيع
Electronic Engineer|Electronics Engineer|Telecommunications Engineer|Communications Engineer|مهندس إلكترونيات|مهندس اتصالات
Instrumentation Engineer|Control Systems Engineer|Controls Engineer|مهندس أجهزة دقيقة|مهندس تحكم|مهندس أنظمة تحكم
AV Engineer|Audio Visual Engineer|ELV Engineer|مهندس أنظمة صوت وصورة|مهندس أنظمة تيار خفيف
HVAC Engineer|HVAC Technician|MEP Engineer|مهندس تكييف|فني تكييف
Electrical Technician|Mechanical Technician|Technician|Electrician|Mechanic|فني كهرباء|فني ميكانيكا|فني|كهربائي|ميكانيكي
Quality Engineer|Quality Control Engineer|Quality Control Inspector|QA/QC Engineer|مهندس جودة|مهندس مراقبة جودة|مراقب جودة
Maintenance Engineer|Maintenance Manager|Maintenance Technician|مهندس صيانة|مدير صيانة|فني صيانة
Facility Manager|Facilities Manager|Facilities Engineer|مهندس مرافق|مدير مرافق
Operations and Maintenance Engineer|Operations & Maintenance Engineer|O&M Engineer|مهندس تشغيل وصيانة
Safety Engineer|HSE Engineer|HSE Officer|Safety Officer|Safety Manager|مهندس سلامة|مسؤول سلامة|مدير سلامة
Occupational Health and Safety Specialist|أخصائي صحة وسلامة مهنية
Environmental Engineer|Environmental Specialist|Sustainability Specialist|مهندس بيئي|أخصائي بيئة|أخصائي استدامة
Chemical Engineer|Petroleum Engineer|Mining Engineer|Geologist|Chemist|مهندس كيميائي|مهندس بترول|مهندس تعدين|جيولوجي|كيميائي
Energy Engineer|Renewable Energy Engineer|Solar Engineer|مهندس طاقة|مهندس طاقة متجددة
Biomedical Engineer|Field Service Engineer|Service Engineer|مهندس أجهزة طبية|مهندس خدمة ميدانية
Quantity Surveyor|Land Surveyor|Cost Engineer|Estimator|مساح كميات|مساح|مهندس تكاليف
CAD Technician|BIM Engineer|BIM Coordinator|Document Controller|مراقب وثائق
Agricultural Engineer|Veterinarian|مهندس زراعي|طبيب بيطري

Nurse|Staff Nurse|Licensed Nurse|Clinical Nurse|Head Nurse|Nursing|Nursing Specialist|Nurse Manager
ممرض|ممرضة|تمريض|أخصائي تمريض|أخصائية تمريض|رئيس تمريض|مدير التمريض
Physician|Doctor|General Practitioner|Consultant Physician|Surgeon|Pediatrician|طبيب|طبيبة|طبيب عام|طبيبة عامة|طبيب استشاري|جراح|طبيب أطفال
Medical Assistant|Dental Assistant|Physiotherapist|Physical Therapist|Occupational Therapist|Dietitian|Nutritionist
مساعد طبي|مساعد طبيب أسنان|أخصائي علاج طبيعي|أخصائي علاج وظيفي|أخصائي تغذية
Medical Laboratory Technologist|Laboratory Technician|Lab Technician|Radiology Technician|أخصائي مختبرات طبية|فني مختبر|فني أشعة
Pharmacy Technician|Clinical Pharmacist|Medical Representative|فني صيدلة|صيدلي سريري|مندوب طبي
Health Informatics|Health Informatics Specialist|Medical Coder|Medical Records Officer|معلوماتية صحية|أخصائي معلوماتية صحية|فني ترميز طبي
Healthcare Administration|Hospital Administration|Health Administration|Healthcare Management|إدارة صحية|إدارة مستشفيات|إدارة المستشفى
Healthcare Administrator|Hospital Administrator|Hospital Director|Medical Director|مدير مستشفى|مدير طبي
Healthcare Operations|Healthcare Operations Manager|Healthcare Operations Leadership|Hospital Operations|Hospital Operations Manager
Healthcare Operations Director|Director of Healthcare Operations|Hospital Operations Director|Health Operations
العمليات الصحية|عمليات المستشفيات|عمليات المستشفى|مدير العمليات الصحية|مدير تشغيل مستشفى
Healthcare Quality Specialist|Health Services Manager|Healthcare Specialist|Public Health Specialist|Public Health
أخصائي جودة صحية|مدير خدمات صحية|أخصائي صحة عامة|الصحة العامة
Patient Services|Patient Experience|Patient Journey|Patient Relations|Patient Access|Patient Care|Patient Safety
Patient Services Manager|Patient Experience Manager|Patient Experience Specialist|Patient Services Representative|Patient Coordinator
خدمات المرضى|تجربة المريض|تجربة المرضى|رحلة المريض|علاقات المرضى|سلامة المرضى|مدير خدمات المرضى|مدير تجربة المريض|أخصائي تجربة المريض
Psychologist|Social Worker|أخصائي نفسي|أخصائي اجتماعي

Supply Chain|Supply Chain Management|Supply Chain Manager|Supply Chain Specialist|Supply Chain Analyst|Supply Chain Coordinator
Supply Chain & Quality Control Manager|Supply Chain and Quality Control Manager|Quality Control|Quality Control Manager|Quality Manager
سلاسل الإمداد|إدارة سلاسل الإمداد|مدير سلاسل الإمداد|مديرة سلاسل الإمداد|أخصائي سلاسل إمداد|محلل سلاسل الإمداد
مدير سلاسل الإمداد ومراقبة الجودة|مديرة سلاسل الإمداد ومراقبة الجودة|مراقبة الجودة|مدير الجودة
Healthcare Supply Chain|Healthcare Supply Chain Manager|Healthcare Supply Operations|Healthcare Procurement|Hospital Supply Chain|Medical Inventory
سلاسل الإمداد الصحية|مدير سلاسل الإمداد الصحية|مشتريات طبية|الإمداد الطبي|الإمداد الصحي
Procurement|Procurement Manager|Procurement Officer|Procurement Engineer|Buyer|Purchasing Manager|Sourcing Specialist
المشتريات|مدير مشتريات|مسؤول مشتريات|مهندس مشتريات|مشتري|أخصائي مشتريات حكومية
Logistics|Logistics Coordinator|Logistics Manager|Logistics Specialist|Inventory Controller|Inventory Manager|Warehouse Manager
الخدمات اللوجستية|لوجستيات|منسق لوجستي|مدير لوجستي|أخصائي لوجستي|مراقب مخزون|مدير مستودع
Warehouse Supervisor|Storekeeper|Warehouse Worker|Dispatcher|Driver|Delivery Driver|Truck Driver|Forklift Operator
مشرف مستودع|أمين مستودع|عامل مستودع|سائق|سائق توصيل|سائق شاحنة|مشغل رافعة شوكية
Pilot|Flight Attendant|Cabin Crew|Airport Operations|طيار|مضيف جوي|مضيفة طيران|عمليات المطار

Analyst|محلل|محللة|Accounting|Finance|Banking|المحاسبة|المالية|المصرفية
Financial Accountant|General Accountant|Cost Accountant|Accounts Payable Accountant|Accounts Receivable Accountant
محاسب مالي|محاسب عام|محاسب تكاليف|محاسب عملاء|محاسب موردين
Finance Manager|Financial Manager|Accounting Manager|Financial Controller|Finance Specialist|Banking / Finance Manager
مدير مالي|مدير حسابات|مراقب مالي|أخصائي مالي|مدير الشؤون المالية
Auditor|Internal Auditor|External Auditor|Audit Manager|مدقق حسابات|مراجع داخلي|مدقق داخلي
Risk Analyst|Risk Manager|Risk Management Specialist|Credit Analyst|Investment Analyst|Financial Advisor
محلل مخاطر|مدير مخاطر|أخصائي إدارة مخاطر|محلل ائتمان|محلل استثمار|مستشار مالي
Bank Teller|Banker|Relationship Manager|Treasury Analyst|Tax Specialist|Insurance Specialist
صراف|مصرفي|مدير علاقات|محلل خزينة|أخصائي ضرائب|أخصائي تأمين
Compliance Officer|Compliance Specialist|Compliance Manager|Governance Specialist|GRC Specialist
مسؤول امتثال|أخصائي امتثال|أخصائي التزام|مدير امتثال|أخصائي حوكمة
Lawyer|Attorney|Legal Advisor|Legal Counsel|Legal Specialist|Contracts Manager|Contract Specialist
محامي|محام|محامية|مستشار قانوني|أخصائي قانوني|مدير عقود|أخصائي عقود
Consultant|Management Consultant|Business Consultant|Strategy Consultant|Strategy Analyst|Strategy Manager
مستشار|مستشار إداري|مستشار أعمال|مستشار استراتيجي|محلل استراتيجي|مدير استراتيجية
Operations Manager|Operations Director|Operations Analyst|Operations Specialist|Operations Coordinator|General Manager
مدير عمليات|مدير العمليات|محلل عمليات|أخصائي عمليات|منسق عمليات|مدير عام
Business Development Manager|Business Development Executive|Business Development|مدير تطوير أعمال|تطوير الأعمال

Human Resources|Human Resources Manager|HR Manager|HR Coordinator|HR Officer|HR Business Partner|HR Generalist
الموارد البشرية|مدير موارد بشرية|منسق موارد بشرية|مسؤول موارد بشرية|شريك أعمال الموارد البشرية
Payroll Specialist|Payroll Accountant|Personnel Officer|أخصائي رواتب|محاسب رواتب|مسؤول شؤون الموظفين
Talent Acquisition|Talent Acquisition Specialist|Talent Acquisition Manager|Recruitment Specialist|Recruitment Coordinator
Recruitment Manager|Recruitment Officer|Recruitment Consultant|Recruitment Director|Recruiting Manager|Recruiting Specialist
استقطاب المواهب|أخصائي استقطاب مواهب|أخصائية استقطاب المواهب|مدير استقطاب المواهب|منسق توظيف|مسؤول توظيف|مسؤولة توظيف|مدير توظيف
Training Specialist|Training Coordinator|Learning and Development Specialist|Trainer|أخصائي تدريب|منسق تدريب|مدرب|مدربة
Administrative Assistant|Administrative Officer|Administrator|Office Manager|Executive Assistant|Secretary|Executive Secretary
مساعد إداري|مساعدة إدارية|موظف إداري|إداري|مدير مكتب|مساعد تنفيذي|سكرتير|سكرتيرة|سكرتير تنفيذي
Government Relations Officer|Government Relations Specialist|Public Relations Officer|Public Relations Specialist
مسؤول علاقات حكومية|أخصائي علاقات حكومية|مسؤول علاقات عامة|أخصائي علاقات عامة

Marketing Manager|Marketing Specialist|Marketing Coordinator|Digital Marketing Specialist|Digital Marketing Manager|Marketing
مدير تسويق|أخصائي تسويق|أخصائية تسويق|منسق تسويق|أخصائي تسويق رقمي|التسويق
Social Media Specialist|Social Media Manager|Brand Manager|Content Creator|Content Writer|Copywriter|Editor|Journalist
أخصائي تواصل اجتماعي|مدير حسابات التواصل الاجتماعي|مدير علامة تجارية|صانع محتوى|كاتب محتوى|كاتب إعلانات|محرر|صحفي
Graphic Designer|Designer|Visual Designer|Motion Designer|Animator|Photographer|Video Editor|Art Director
مصمم جرافيك|مصممة جرافيك|مصمم|مصممة|مصمم موشن جرافيك|مصور|محرر فيديو|مخرج فني
Sales Representative|Sales Associate|Sales Executive|Sales Engineer|Sales Manager|Sales Specialist|Sales Coordinator
مندوب مبيعات|ممثل مبيعات|بائع|بائعة|تنفيذي مبيعات|مهندس مبيعات|مدير مبيعات|أخصائي مبيعات|منسق مبيعات
Account Manager|Account Executive|Key Account Manager|Customer Success Manager|Customer Service|Customer Support
Customer Service Agent|Customer Service Specialist|Customer Support Specialist|Customer Experience Specialist|Call Center Agent
مدير حساب|مدير حسابات العملاء|مدير نجاح العملاء|خدمة العملاء|ممثل خدمات العملاء|موظف خدمة عملاء|أخصائي خدمة عملاء|أخصائي تجربة العميل|موظف مركز اتصال
Real Estate Agent|Property Manager|Real Estate Broker|وكيل عقاري|مدير أملاك|وسيط عقاري

Teacher|English Teacher|Math Teacher|Mathematics Teacher|Science Teacher|Arabic Teacher|Teaching Assistant|Lecturer|Professor
معلم|معلمة|مدرس|مدرسة|معلم لغة إنجليزية|معلم رياضيات|معلم علوم|معلم لغة عربية|معيد|محاضر|أستاذ جامعي
Researcher|Research Assistant|Academic Advisor|Translator|Interpreter|باحث|باحثة|مساعد باحث|مرشد أكاديمي|مترجم|مترجمة|مترجم فوري
Hotel Manager|Front Desk Agent|Restaurant Manager|Chef|Cook|Barista|Waiter|Waitress|Cashier|Store Manager|Retail Sales Associate
مدير فندق|موظف استقبال فندق|مدير مطعم|طاه|طباخ|باريستا|نادل|نادلة|كاشير|أمين صندوق|مدير متجر
Security Guard|Security Officer|Security Supervisor|Cleaner|Housekeeper|حارس أمن|رجل أمن|مشرف أمن|عامل نظافة
Event Coordinator|Event Manager|Tour Guide|Travel Consultant|منسق فعاليات|مدير فعاليات|مرشد سياحي|مستشار سفر

Computer and Information Systems Manager|مدير أنظمة المعلومات والحاسب
Medical and Health Services Manager|مدير الخدمات الطبية والصحية
Training and Development Specialist|أخصائي تدريب وتطوير
Tourism Manager|Tourism Specialist|مدير سياحة|أخصائي سياحة
Aerospace Engineer|Aviation Engineer|Aircraft Maintenance Engineer|مهندس طيران|مهندس صيانة طائرات
Applied Mathematics|Mathematics|Physics|Chemistry|Biology|Economics|Statistics
الرياضيات|الفيزياء|الكيمياء|الأحياء|الاقتصاد|الإحصاء
AI engineer|AV engineer|HVAC engineer|ELV engineer
Tamheer|تمهير|Cooperative Training|تدريب تعاوني|Graduate Development Program|برنامج تطوير الخريجين
Clinical Workflow Analyst|Clinical Analyst|Clinical Data Analyst|Emergency Nurse|Emergency Room Nurse|Emergency Physician
محلل سير العمل السريري|محلل بيانات سريرية|ممرض طوارئ|ممرضة طوارئ|طبيب طوارئ
Geotechnical Engineer|Photonics Engineer|Optical Engineer|Optometrist|مهندس جيوتقني|مهندس بصريات|أخصائي بصريات
C++ Engineer|C# Engineer|Python Engineer|Java Engineer|مهندس برمجيات تطبيقات الجوال|Software Engineer Machine Learning
Teacher Assistant|Assistant Teacher|English Language Teacher|مساعد معلم|مساعدة معلمة|معلمة رياضيات|معلمة علوم|معلمة لغة إنجليزية
محاسبة مالية|محاسبة عامة|محاسبة تكاليف|أخصائية محاسبة|محللة استثمار|أخصائية تقنية المعلومات
City Manager|Company Secretary|Remote Sensing Cartographer|مدير مدينة|أمين سر الشركة|أخصائي استشعار عن بعد
Developer|Programmer|Web Development|Embedded Software Engineer|Firmware Engineer
مطور|مطورة|مبرمج|مبرمجة|تطوير الويب|مهندس برمجيات مدمجة
Product Management|Project Management Specialist|Project Management Officer|Change Management Specialist
إدارة المنتجات|أخصائي إدارة مشاريع|مسؤول إدارة مشاريع|أخصائي إدارة التغيير
Tour Operator|Front Office Manager|Hospitality Manager|Medical Secretary|Healthcare Consultant|Healthcare Analyst
مشغل رحلات|مدير مكتب أمامي|مدير ضيافة|سكرتير طبي|استشاري رعاية صحية|محلل رعاية صحية
Internship|Intern|Co-op|Coop Training|Graduate Trainee|Apprenticeship|Trainee|فرص تدريبية|تدريب|تدريب عملي|متدرب|متدربة
Application Analyst|Clinical Data Steward|Front-end Developer|PLC Engineer|Special Topics Instructor|Control Systems
محلل تطبيقات|مسؤول بيانات سريرية|مدرب متخصص|أنظمة التحكم|أنظمة تحكم
Tamheer Program|برنامج تمهير|التدريب التعاوني|coop|Graduate program|برنامج الخريجين|graduate programme
graduate development programme|برنامج حديثي التخرج|تدريب صيفي|internships
Fitness Trainer|مدرب لياقة|مدربة لياقة|مستشارة إدارية|ممثل خدمة العملاء|ممثلة خدمة العملاء|طيارة
عالم البيانات|عالمة البيانات|معلم اللغة الإنجليزية|معلمة اللغة الإنجليزية
Digital Designer|Environmental Scientist|Veterinary Assistant|Occupational Therapist Assistant
Accounts Payable Specialist|Payroll Manager|Purchasing Specialist|Inventory Specialist|Data Governance Specialist
أخصائي حوكمة البيانات|أخصائي إدارة بيانات|أخصائي مخزون|مدير الرواتب|أخصائية موارد بشرية وتدريب
Operations Supervisor|Business Operations Manager|Service Delivery Manager|IT Project Manager|Data Center Technician
مسؤول خدمات|مشرف عمليات|مدير عمليات الأعمال|مدير مشروع تقنية معلومات|فني مركز بيانات
GIS Specialist|GIS Analyst|GIS Developer|Cartographer|Map Designer|أخصائي نظم معلومات جغرافية|محلل نظم معلومات جغرافية
Health Educator|Public Health Officer|Speech Therapist|Speech Language Pathologist
مثقف صحي|أخصائي تثقيف صحي|أخصائي تخاطب|أخصائي نطق ولغة`;
const prefixes = 'Senior|Junior|Assistant|Lead|Staff|Principal|Associate|Graduate|Trainee|Intern|Entry Level|Chief|Head of|Director of|Tamheer|متدرب|متدربة|خبير|خبيرة|مساعد|مساعدة|تمهير|Tamheer Program|برنامج تمهير|Graduate Program|Remote|Hybrid|عن بعد';
const suffixes = 'Intern|Trainee|Internship|Graduate|Tamheer|Co-op|COOP|أول|أولى|مساعد|مساعدة|متدرب|متدربة|تمهير|تدريب تعاوني|Graduate Programme|Graduate Program|Tamheer Program|برنامج تمهير|Remote|Hybrid|عن بعد';
const places = 'Riyadh|Riyadh Region|الرياض|منطقة الرياض|Jeddah|Jiddah|جدة|Dammam|الدمام|Makkah|Mecca|مكة|مكة المكرمة|Medina|Madinah|المدينة المنورة|Tabuk|تبوك|Al Khobar|Khobar|Al-Khobar|الخبر|Abha|أبها|Taif|الطائف|Hail|حائل|Buraidah|بريدة|Al Qassim|Qassim|القصيم|Jazan|Jizan|جازان|Najran|نجران|Jubail|Al Jubail|الجبيل|Yanbu|ينبع|Dhahran|الظهران|Al Ahsa|الأحساء|Al Ula|AlUla|العلا|Khamis Mushait|خميس مشيط|Eastern Province|المنطقة الشرقية';

function key(text) {
  return text.normalize('NFKC').toLowerCase()
    .replace(/[\u0640\u064b-\u065f\u0670]/gu, '').replace(/[أإآ]/gu, 'ا')
    .replace(/[‐‑‒–—]/gu, '-').replace(/\s+/gu, ' ').trim();
}

const exact = new Map();
const folded = new Map();
for (const word of terms.split(/[|\n]/u).filter(Boolean)) {
  exact.set(word, word);
  const lower = word.toLowerCase();
  if (!exact.has(lower)) exact.set(lower, lower);
  const normal = key(word);
  if (!folded.has(normal)) folded.set(normal, word);
}
const before = prefixes.split('|').map(word => [key(word) + ' ', word]);
const after = suffixes.split('|').map(word => [' ' + key(word), word]);

// The returned value is always built from catalog constants. Never pass a
// matching slice of client text on to the job provider.
function exactRole(title) {
  if (typeof title !== 'string' || title.length > 120 || /[^\x20-\x7e\x80-\u{10ffff}]|\u0085/u.test(title)) return null;
  if (exact.has(title)) return exact.get(title);
  const normalized = key(title);
  if (folded.has(normalized)) return folded.get(normalized);
  for (const [pattern, rank] of before) {
    if (!normalized.startsWith(pattern)) continue;
    const role = folded.get(normalized.slice(pattern.length));
    if (role) return rank + ' ' + role;
  }
  for (const [pattern, rank] of after) {
    if (!normalized.endsWith(pattern)) continue;
    const role = folded.get(normalized.slice(0, -pattern.length));
    if (role) return role + ' ' + rank;
  }
  return null;
}

// Strip only a complete Saudi place label. Free text on either side of a
// recognized role may instead be a name, a negation or a different job.
const place = '(?:' + places.split('|').map(key).sort((a, b) => b.length - a.length).join('|') + ')';
const labels = [
  new RegExp('^' + place + '(?:\\s*[-/,،]\\s*|\\s+)(.+)$', 'u'),
  new RegExp('^(.+?)(?:\\s+(?:(?:in|في)\\s+)?|\\s*[-/,،]\\s*)' + place + '$', 'u'),
  new RegExp('^(.+?)\\s*\\(\\s*' + place + '\\s*\\)$', 'u')
];

export function approvedCVTitle(title) {
  if (typeof title !== 'string' || title.length > 120 || /[^\x20-\x7e\x80-\u{10ffff}]|\u0085/u.test(title)) return null;
  const direct = exactRole(title);
  if (direct) return direct;
  const normalized = key(title);
  for (const pattern of labels) {
    const matched = normalized.match(pattern);
    if (matched) return folded.get(matched[1]) ?? exactRole(matched[1]);
  }
  return null;
}
