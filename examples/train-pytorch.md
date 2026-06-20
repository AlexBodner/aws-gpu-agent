# Example: run a PyTorch job on AWS GPU

From a local git repo:

```bash
NAME=llm REGION=us-east-1 INSTANCE_TYPE=g5.xlarge aws-gpu create
NAME=llm REGION=us-east-1 aws-gpu status
NAME=llm REGION=us-east-1 aws-gpu push .
NAME=llm REGION=us-east-1 aws-gpu ssh "cd $(basename "$PWD") && pip install -r requirements.txt"
NAME=llm REGION=us-east-1 aws-gpu run "cd $(basename "$PWD") && python train.py" train
NAME=llm REGION=us-east-1 aws-gpu logs train.log
NAME=llm REGION=us-east-1 aws-gpu pull "$(basename "$PWD")/outputs" ./outputs
NAME=llm REGION=us-east-1 aws-gpu stop
```

For inference servers, start them with `run` too:

```bash
NAME=llm REGION=us-east-1 aws-gpu run "cd app && python serve.py --host 0.0.0.0 --port 8000" serve
```

The default security group only opens SSH. Open application ports deliberately
and close them when no longer needed.
