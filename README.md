# Azure Hyper-V Lab

A practice lab in Azure that you build by clicking buttons.

You get one Windows Server in Azure. On it, an app called **Hyper-V Lab Studio** creates virtual machines (VMs) for you.

## Who is it for?

Anyone who wants to learn or test Windows Server without owning hardware: students, IT admins, and people preparing for exams or demos.

It is a **practice lab only**. Do not use it for real work or real data.

## Before you start

- You need an **Azure subscription** where you are allowed to create resources and assign roles (for example, Owner).
- **It costs money.** Stop the server in the Azure portal when you are not using it. You still pay a little for the disks.
- Use a **password made only for this lab**.

## Step 1: Create the server

[![Deploy to Azure](https://aka.ms/deploytoazurebutton)](https://portal.azure.com/#create/Microsoft.Template/uri/https%3A%2F%2Fraw.githubusercontent.com%2Fgeorge-markou%2FAzure-Hyper-V-Lab%2Fmain%2Fmain.json)

1. Click **Deploy to Azure**.
2. Choose your subscription, resource group and region.
3. Type a server name, a username and a password.
4. In **Rdp Source Address Prefix**, replace `*` with your public IP address. This stops strangers from trying to sign in.
5. Click **Review + create**, then **Create**.

## Step 2: Sign in to the server

1. In the Azure portal, open your new server.
2. Go to **Extensions + applications** and wait until both items say succeeded.
3. Connect with **Remote Desktop**, using the username and password from Step 1.
4. Double-click **Hyper-V Lab Studio** on the desktop.

## Step 3: Build your lab

![Preview of the Hyper-V Lab Studio home screen](./images/studio-home-preview.png)

*The pictures on this page are previews. Your screen may look a little different.*

**Do Bootstrap first, then Active Directory. Everything else is optional.**

Build one thing at a time. When Windows asks for permission, allow it. When it finishes you see **Setup completed**.

### 1. Bootstrap (do this once)

This downloads Windows Server and prepares it for your VMs.

1. Click **Bootstrap**.
2. Click **Start Bootstrap**.
3. Wait until it finishes.

If it says the files are already there, skip to the next one.

![Preview of the Bootstrap screen](./images/studio-bootstrap-preview.png)

### 2. Active Directory

This creates a domain with sample users.

1. Click **Active Directory**.
2. Leave the settings as they are.
3. Click **Start build**.
4. Type a lab password. **Remember it**, you will need it again.

![Preview of the Active Directory screen](./images/studio-ad-preview.png)

To try it: open **Hyper-V Manager**, open `LAB-DC01` and sign in as `CORP\Administrator` with your lab password.

### 3. Web + SQL (optional)

This adds a sample website with a database.

1. Click **Web + SQL**.
2. Click **Start build**.
3. Type the **same password** as Active Directory.

To try it: open `LAB-WEB01` and double-click the **Zava - Meals and Greens** icon on its desktop.

By starting this build you accept the [SQL Server license terms](https://aka.ms/useterms).

### 4. Windows 11 (optional)

This adds one or two Windows 11 computers to your domain.

1. Click **Windows 11**.
2. Choose 1 or 2 computers.
3. Click **Add clients**.
4. Type the **same password** as Active Directory.

To try it: open `LAB-PC01` and sign in with your domain.

The first build takes longer, because Windows 11 has to be downloaded and prepared. It is then reused. This is a 90-day evaluation; read the [evaluation terms](https://www.microsoft.com/en-us/evalcenter/evaluate-windows-11-enterprise) first.

### 5. Azure Arc (optional)

This lets you see and manage your lab servers from the Azure portal. Azure services may cost extra.

Do this once first. In the Azure portal, open **Cloud Shell** (Bash) and run:

```sh
for p in Microsoft.HybridCompute Microsoft.GuestConfiguration Microsoft.HybridConnectivity; do
  az provider register --namespace "$p" --wait
done
```

Then, in the app:

1. Click **Azure Arc**.
2. Click **Connect servers**.
3. Type your lab password.
4. Check the subscription and server names. If they are right, type `yes` and click **Send response**.

Your servers appear in the Azure portal under **Azure Arc > Machines**.

## While it is building

![Preview of the progress screen](./images/studio-progress-preview.png)

- The boxes show which step it is on. Some steps take a long time.
- If it fails, open **Setup activity** and read the error.
- If you close the app, you can let the build continue. Open the app again to check on it.
- Never type a password in the confirmation box.

## Remove VMs

1. Click **Review VMs**.
2. Click **Scan host VMs**.
3. Tick the VMs you want to delete.
4. Click **Review selected VMs for removal** and confirm.

**This cannot be undone.** The downloaded files are kept, so you can build again.

If a VM was connected to Azure Arc, also delete it in the Azure portal under **Azure Arc > Machines**.

![Preview of the Review VMs screen](./images/studio-review-preview.png)

## Delete everything

In the Azure portal, open your **resource group** and click **Delete resource group**.

**This deletes everything in that group**, so check what is inside first.

## Something wrong?

| Problem | Try this |
| --- | --- |
| The server will not deploy | Choose another region or server size. |
| A button is greyed out | Read the message on that screen. Something needs to be done first. |
| A build failed | Read **Setup activity**. Remove the half-built VMs before trying again. |
| A password is not accepted | Use the same password you typed for Active Directory. |

Still stuck? [Open an issue](https://github.com/george-markou/Azure-Hyper-V-Lab/issues) and include the error. Remove passwords and subscription details first.

## What is inside

![Diagram of what gets created in Azure](./images/azure-hyperv-lab.png)

Made by George Markou. This is an independent project, not a Microsoft product.
