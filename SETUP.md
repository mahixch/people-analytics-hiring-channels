# Getting this onto GitHub

Two routes. Pick **A** if you'd rather not touch a terminal — it takes about
five minutes and the result is identical for anyone looking at the repo.

---

## Route A — browser only, no git

1. Unzip the folder somewhere you can find it.
2. Go to **github.com/new**.
   - Repository name: `people-analytics-hiring-channels`
     (descriptive beats clever — a recruiter scanning your profile should
     know what it is from the name alone)
   - **Public**
   - Do **not** tick "Add a README" — you already have one.
3. On the empty repo page, click **uploading an existing file**.
4. Drag in the contents of the unzipped folder — the `README.md`, and the
   `data`, `sql`, `powerbi`, `docs` and `tests` folders. Drag the *contents*,
   not the outer folder, or everything ends up one level too deep.
5. Commit message: `People Analytics portfolio: hiring channel economics`
6. **Commit changes**.

Skip the hidden `.git` folder if your file manager shows it; it isn't needed
for this route.

---

## Route B — git, already set up for you

The unzipped folder is already a git repository with the first commit made.
You only need to point it at GitHub.

```bash
cd people-analytics-portfolio

# Put your own name on the commit (it currently says "Your Name")
git config user.name  "Your Name"
git config user.email "you@example.com"
git commit --amend --reset-author --no-edit

# Create the repo and push, if you have the GitHub CLI
gh repo create people-analytics-hiring-channels --public --source=. --push

# ...or create it on github.com/new first, then
git remote add origin https://github.com/<your-username>/people-analytics-hiring-channels.git
git branch -M main
git push -u origin main
```

---

## Then, in this order

**1. Check it renders.** Open the repo. The README should show the finding in
euros in the first screen, and the tables should render as tables. If anything
looks like raw text, the file lost its `.md` extension in upload.

**2. Add the repo description and topics.** Top right, the gear icon next to
"About":
- Description: `Does agency recruiting spend pay for itself? SQL + Power BI analysis of hiring channel economics.`
- Topics: `people-analytics` `hr-analytics` `sql` `powerbi` `hris` `duckdb`

Topics matter more than they look — they're how the repo surfaces in GitHub
search, and they tell a reviewer the vocabulary you work in.

**3. Publish the dashboard** and paste the link into the README table where it
says *(add your published Power BI link here)*. Until that's filled in, the
most clickable row in your README is a dead end.

**4. Pin the repo** to your GitHub profile. Profile → Customize your pins.

---

## One thing to decide before you push

The commit message includes a `Co-Authored-By: Claude` line, because I wrote
most of this code with you. That line will be visible in your commit history.

You can remove it — `git commit --amend` and delete the last two lines — but
think about it first. My honest read: **disclosing is the stronger position.**
Using AI tooling well is not a mark against an analytics candidate in 2026, and
being straightforward about it is a much better look than having a reviewer
wonder. What you'd be judged on is whether you understand the work, and
`docs/FINDINGS.md` — particularly the "what would change this conclusion"
sections — is what demonstrates that.

What you should *not* do is present the analysis as a real-world discovery.
The README already says the data is synthetic and the effects are planted.
Leave that in.

If it comes up in interview, the answer that lands is the plain one: you
designed the data model and the questions, used AI to accelerate the SQL and
the generator, and can walk through any query in the repo. Then be able to do
that — the point-in-time headcount query in `sql/06` and the censoring logic
in `sql/07` are the two most likely to be probed.
