echo hola $(whoami)
echo hoy es $(date)
echo $SLURM_CPUS_PER_TASK =Number of CPUs requested with -c
echo $SLURM_JOB_ID = The job ID
echo $SLURM_JOB_NAME = The name of the job defined with -J
echo $SLURM_SUBMIT_DIR = The working directory defied with -D
echo $SLURM_ARRAY_TASK_ID
