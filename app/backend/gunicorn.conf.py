bind = "0.0.0.0:8000"
# One process keeps Prometheus counters in a single registry; threads handle concurrency.
workers = 1
threads = 8
worker_class = "gthread"
timeout = 30
graceful_timeout = 20
# Write the heartbeat file to memory: the root filesystem is read-only in Kubernetes
worker_tmp_dir = "/dev/shm"
accesslog = "-"
access_log_format = '%(h)s "%(r)s" %(s)s %(b)s %(M)sms'
