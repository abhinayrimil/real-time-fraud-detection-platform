# Container-image Lambda per FINSEC-FRAUD-RT-01: xgboost/numpy need
# pre-compiled C/C++ extensions that don't fit cleanly in a zip-deployed
# Lambda layer at this size, so the scoring function ships as an image.
FROM public.ecr.aws/lambda/python:3.11

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY handler.py .

CMD ["handler.lambda_handler"]
