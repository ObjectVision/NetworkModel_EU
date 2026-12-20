Running NetworkModel_EU lambda sweeps on this machine
=====================================================

This folder lets this machine run a share of the lambda sweeps of the pharmacy analysis in the Optimal project. A lambda sweep is a series of location optimisations for one region, solved in Julia. jobs.csv in this folder says which sweeps this machine runs. The results are written back into this folder, which OneDrive syncs to the owner of the folder.

What you need
- This folder synced on this machine under your own account. If it was shared with you, choose "Add shortcut to My files" in OneDrive on the web, and wait until the folder has synced.
- Internet access, the first time: Julia and its packages are downloaded, about 1 GB, into your user profile.
- A few GB free on drive C:. The sweeps work in C:\LocalData\networkmodel_eu_sweeps.

Starting
Double-click START_SWEEPS.cmd in this folder. The window shows what happens:
1. It shows the machine name and how many sweeps jobs.csv gives it. If it says 0, tell the owner of the folder the machine name it shows.
2. If Julia is missing, it offers to install juliaup with winget, for your account only. Answer y.
3. It asks how many sweeps may run at once. Each sweep keeps one core busy and uses 1 to 4 GB of memory. Press Enter for the suggested number, or type a lower one if you keep working on this machine.
4. The first time, it runs a smoke test of a few minutes: it sweeps Luxembourg and checks that the result equals that of the owner's machine. If it does not, it stops, and the owner sees why.
5. It starts the runner, which prints a line for every sweep it starts or finishes.

While it runs
- Leave the window open. The sweeps run at below-normal priority, so the machine stays usable.
- A sweep takes from a few minutes to many hours, depending on the region.
- When the window shows "IDLE  no sweeps to run", this machine has finished its share. The runner then keeps waiting in case more sweeps are assigned to it; you can close the window.

Stopping and restarting
- Closing the window stops new sweeps from starting. Sweeps that are already running go on in the background until they finish.
- After a restart of the machine, or when you closed the window, double-click START_SWEEPS.cmd again. Finished sweeps are skipped, running sweeps are picked up, and a sweep that a restart interrupted starts again from the beginning.
- If you need the machine back right away, close the window, end the julia.exe processes in Task Manager, and tell the owner of the folder, who moves the remaining sweeps to another machine.

The data
The input files contain pharmacy locations that were supplied for the Optimal project only. Do not copy them anywhere else. When the owner of the folder tells you the sweeps are done, delete C:\LocalData\networkmodel_eu_sweeps.
