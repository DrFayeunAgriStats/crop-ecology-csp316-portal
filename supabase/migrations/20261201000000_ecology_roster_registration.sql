create schema if not exists ecology_internal;
revoke all on schema ecology_internal from public, anon, authenticated;

create table if not exists ecology_internal.student_roster (
  email text primary key,
  full_name text not null,
  matric_number text not null unique
);

insert into ecology_internal.student_roster (full_name, matric_number, email) values
('Ogunmola Iyanuoluwa','CSP/25/5725','iyanuoluwaogunmola@gmail.com'),
('Obiaboh Abraham Ojo','CSP/25/5721','abrahamobiaboh011@gmail.com'),
('Adefioye Adeola Esther','CSP/25/5688','adefioyeadeola09@gmail.com'),
('Babalola Damilola Precious','CSP/25/5704','preciousdamilola875@gmail.com'),
('Olalemi Samuel Ekundayo','CSP/25/5730','samuelolalemi3@gmail.com'),
('Iluyomade Teniola','CSP/25/5711','teniolailuyomade92@gmail.com'),
('Oni Oluwafunmito Miracle','CSP/25/5738','onioluwafunto62@gmail.com'),
('Adebayo Oluwanifemi Mary','CSP/25/5683','adebayooluwanifemi0008@gmail.com'),
('Adebayo Oluwatobiloba Adewumi','CSP/25/5684','Adebayooluwatobiloba83@gmail.com'),
('Adeniyi Israel Oluwayomi','CSP/25/5691','adeniyiisrael663@gmail.com'),
('Akinwale Daniel Oluwaseun','CSP/25/5697','danielakinwale2008@gmail.com'),
('Adesola Blessing Oluwabukola','202690013728IH','adesolablessing00@gmail.com'),
('Ojih Anita Ochanya','CSP/25/5727','ojihanita64@gmail.com'),
('Njoku Cynthia Ngozi','CSP/25/5719','njokucynthia125@gmail.com'),
('Kayode Success Mary','CSP/25/5715','haryormikun22@gmail.com'),
('UdIe Emmanuel Betiang','202690013313DF','udieemmanuel4193@gmail.com'),
('Joseph Peace Tunmise','CSP/25/5713','peacetunmise58@gmail.com'),
('Odejide Omotolani Mary','CSP/25/5723','omotolaniodejide169@gmail.com'),
('Kaka Olamide Omolara','CSP/25/5714','Kakaomolara00@gmail.com'),
('Abdulateef Mutawakil Opeloyeru','CSP/25/5679','mutawakilopeloyeruabdulateef@gmail.com'),
('Obisesan Muniroh Asabi','CSP/25/5722','temidayoashabi5@gmail.com'),
('Augustine Ayomide Benice','CSP/25/5702','bolamercy600@gmail.com'),
('Owoputi Catherine Olanike','CSP/25/5740','catherineowoputi@gmail.com'),
('Oluwatosin Oluwatobiloba Raymond','CSP/25/5734','oluwatobilobatobex567@gmail.com'),
('Urunne Oluwaseyifunmi Grace','CSP/25/5747','anabellaurunne@gmail.com'),
('Adebayo Joy Omowumi','CSP/25/5685','adebayojoy159@gmail.com'),
('Abdulazeez Abdulsobur Aweda','CSP/25/5680','abdulazeezabdulsobur1@gmail.com'),
('Jackson Comfort Anietie','CSP/25/5712','commymandu2000@gmail.com'),
('Abolade Folashade Florence','CSP/25/5681','aboladefolashade483@gmail.com'),
('Jimoh Waliyu Akinbolade','202690000335AE','Waliyulahij@gmail.com'),
('Okediji Marvellous Oluwadarasimi','202690014617FI','marveydc10@gmail.com'),
('Adegbayi Lydia Excel','CSP/25/5689','adegbayilydia568@gmail.com'),
('Afolayan Isaac Olarewaju','CSP/25/1476','afolayanolanrewaju862@gmail.com'),
('Tajudeen Kehinde','CSP/25/5745','kehindetajudeen15@gmail.com'),
('Emmanuel Fortune Okekeni','CSP/25/5707','fortuneokekeni001@gmail.com'),
('Akinnibosun Ezekiel Dotun','202690013754JE','akinnibosunezekiel@gmail.com'),
('Onyeabor Benson Ikechukwu','CSP/25/5739','bensononyeabor@gmail.com'),
('Omoriwo Titilayo Funmilayo','CSP/23/5737','titilayoprecious607@gmail.com'),
('Fache Faith Onyioza','CSP/25/5708','fachefaith4@gmail.com'),
('Komolafe Timilehin Sunday','CSP/25/5716','komolafetimilehin065@gmail.com'),
('Ajadi Phebe Oluwapamilerinayo','202690055954HE','phebeajadi@gmail.com')
on conflict (email) do update set full_name=excluded.full_name, matric_number=excluded.matric_number;

create or replace function public.ecology_validate_registration(p_email text, p_full_name text, p_matric_number text)
returns boolean language sql security definer set search_path = pg_catalog
as $$
  select exists (
    select 1 from ecology_internal.student_roster r
    where lower(r.email)=lower(btrim(p_email))
      and upper(regexp_replace(btrim(r.matric_number),'[[:space:]]+','','g'))=upper(regexp_replace(btrim(p_matric_number),'[[:space:]]+','','g'))
      and lower(regexp_replace(btrim(r.full_name),'[[:space:]]+',' ','g'))=lower(regexp_replace(btrim(p_full_name),'[[:space:]]+',' ','g'))
  );
$$;
revoke all on function public.ecology_validate_registration(text,text,text) from public;
grant execute on function public.ecology_validate_registration(text,text,text) to anon, authenticated;

create or replace function public.ecology_enroll_from_roster()
returns boolean language plpgsql security definer set search_path = pg_catalog
as $$
declare v_uid uuid := auth.uid(); v_match boolean := false;
begin
  if v_uid is null then return false; end if;
  select exists (
    select 1 from auth.users u
    join public.profiles p on p.id=u.id
    join ecology_internal.student_roster r
      on lower(r.email)=lower(u.email)
     and upper(regexp_replace(btrim(r.matric_number),'[[:space:]]+','','g'))=upper(regexp_replace(btrim(p.matric_number),'[[:space:]]+','','g'))
     and lower(regexp_replace(btrim(r.full_name),'[[:space:]]+',' ','g'))=lower(regexp_replace(btrim(p.full_name),'[[:space:]]+',' ','g'))
    where u.id=v_uid
  ) into v_match;
  if not v_match then return false; end if;
  insert into public.ecology_enrollments(user_id,status,requested_at,reviewed_at)
    values(v_uid,'approved',now(),now())
    on conflict(user_id) do update set status='approved',
      reviewed_at=coalesce(public.ecology_enrollments.reviewed_at,now()), reviewed_by=null;
  return true;
end;
$$;
revoke all on function public.ecology_enroll_from_roster() from public;
grant execute on function public.ecology_enroll_from_roster() to authenticated;
